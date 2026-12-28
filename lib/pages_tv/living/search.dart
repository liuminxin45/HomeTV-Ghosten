import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'activity.dart';
import 'agent_search.dart';
import 'art.dart';
import 'cinema_hero.dart';
import 'cloud.dart';
import 'cloud_search.dart';
import 'hold.dart';
import 'initials.dart';
import 'library.dart';
import 'media_search.dart';
import 'media_text.dart' show mediaOrdinal;
import 'motion.dart';
import 'naming_index.dart' show Data;
import 'phone_input.dart';
import 'row_window.dart';
import 'search_provider.dart';
import 'search_titles.dart';
import 'title_choices.dart';
import 'trial.dart';
import 'trial_frames.dart';
import 'tv_icons.dart';
import 'video_intent.dart';
import 'video_room.dart' show VideoTile;
import 'video_source.dart';
import 'voice_acquire.dart';
import 'voice_command.dart';
import 'voice_host.dart';
import 'voice_intent.dart';
import 'voice_overlay.dart';
import 'voice_research.dart';
import 'voice_session.dart';
import 'voice_surface.dart';
import 'watch_hub.dart';
import 'watch_intent.dart';

/// One search surface. Switching scope discards the old query and its results.
class SearchPage extends StatefulWidget {
  const SearchPage({
    super.key,
    required this.library,
    required this.onOpen,
    this.panelFocus,
    this.onHeader,
    this.active = false,
    this.onHold,
    this.onVideo,
    this.videoSource,
    this.videoOnly = false,
    this.youtube = false,
    this.onVoicePlay,
    this.voiceFactory = VoiceSession.new,
    this.voiceSaves,
    this.overlay,
    this.engine = const MediaSearch(),
  });

  final ValueChanged<VideoIntent>? onVideo;
  final VideoSource? videoSource;
  final bool videoOnly, youtube;
  final VoiceFactory voiceFactory;
  final VoiceSaves? voiceSaves;
  final VoiceTarget? overlay;
  final LivingLibrary library;
  final MediaSearch engine;
  final ValueChanged<Work> onOpen;
  final FocusNode? panelFocus;
  final VoidCallback? onHeader;
  final bool active;
  final ValueChanged<Work>? onHold;
  final void Function(Work, int?)? onVoicePlay;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

typedef _VoiceOrder = ({VoiceAcquisition request, Future<VoiceDestination?> destination});

class _SearchPageState extends State<SearchPage> with WidgetsBindingObserver {
  static const _characters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  static const _columns = 6;
  static const _resultsAcross = 3;

  final _standalone = FocusNode(debugLabel: 'Search');
  final _hold = RemoteHold();
  bool get _embedded => widget.panelFocus != null;
  bool get _active => !_embedded || widget.active;
  FocusNode get _focus => widget.panelFocus ?? _standalone;
  String _query = '';
  TitleHint? _confirmed;
  String? _notice;
  Timer? _debounce;
  SearchSession<Work>? _job;
  PrivateSearchProvider? _private;
  bool _hasCloud = false;
  bool _hasPair = false, _looking = false;
  bool get _canLookup =>
      _hasPair &&
      !_looking &&
      _active &&
      _private == null &&
      !widget.library.kids &&
      widget.library.networkSearch &&
      canLookUpTitle(_query.trim());
  // A lookup never owns the network session or blocks opening a card.
  int _lookupToken = 0;
  List<TitleHint> _suggestions = const [];
  int? _hintIndex;
  String? _aiNote;
  bool _submitted = false;
  bool get _choosingName => _hintIndex != null;
  bool get _eligibleMiss =>
      _submitted &&
      _confirmed == null &&
      _hits.isEmpty &&
      _query.trim().runes.where((r) => _meaningful.hasMatch(String.fromCharCode(r))).take(2).length == 2;
  static final _meaningful = RegExp(r'[a-zA-Z0-9\u3400-\u9fff]');
  int _epoch = 0;
  int _intent = 0;
  late String _profile;
  bool get _showCloud => _hasCloud && !widget.library.kids;
  bool get _hasSites => widget.engine.hasSites(widget.library);
  bool get _canSubmit => _private == null && widget.library.networkSearch && _hasSites;

  int? _openingIntent;
  bool get _opening => _openingIntent == _intent;
  int _cloudCheck = 0;
  late bool _networkEnabled;
  bool _waiting = false;

  // Input methods, six rows of keys, then editing controls.
  int _row = 0;
  int _col = 0;
  int? _result;
  // Cache complete rows. Static letters share a row layer instead of
  // producing 36 independent compositor layers on the TV GPU.
  final _letterRows = <(int, int, bool, bool), Widget>{};
  final _keyboardChanges = ValueNotifier<int>(0);
  ui.Image? _wash;

  static ui.Image _background() {
    final recorder = ui.PictureRecorder();
    const bounds = Rect.fromLTWH(0, 0, 192, 108);
    const gradient = RadialGradient(center: Alignment(-.75, -1.15), radius: 1.52, colors: [Color(0xff242a38), ink]);
    Canvas(recorder).drawRect(bounds, Paint()..shader = gradient.createShader(bounds));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(192, 108);
    picture.dispose();
    return image;
  }

  VideoSource? _videos;
  VideoBatch? _batch;
  VideoIntent? _spokenVideo;
  int? _videoFocus;
  bool _videoFailed = false;
  bool get _videoShown => _allowed && !_choosingName && !_listening && (_videoFailed || _batch != null);
  void _clearVideo() {
    if (widget.videoSource == null) _videos?.close();
    _videos = null;
    _batch = null;
    _videoFocus = null;
    _videoFailed = false;
  }

  Future<void> _findVideos(String word, int epoch) async {
    if (widget.overlay != null || widget.onVideo == null || !_allowed || word.isEmpty) return;
    final api = _videos = widget.videoSource ?? BiliVideo();
    bool valid() => mounted && _allowed && _epoch == epoch && _query.trim() == word && _videos == api;
    try {
      final batch = await api.load(VideoLane.search, null, query: word);
      if (valid()) setState(() => _batch = batch);
    } catch (_) {
      if (valid()) setState(() => _videoFailed = true);
    }
  }

  void _goYouTube() {
    if (!_videoShown || widget.overlay != null || _private != null || widget.videoOnly || _query.trim().isEmpty) return;
    widget.onVideo?.call(VideoIntent(VideoAction.find, query: _query.trim(), service: 'youtube'));
  }

  void _goVideo([int index = 0]) {
    if (_videoShown) {
      widget.onVideo?.call(
        VideoIntent(VideoAction.find, query: _query.trim(), service: 'bili', batch: _batch, index: index),
      );
    }
  }

  Widget _videoSection() {
    final posts = _batch?.posts ?? const <VideoPost>[];
    final ytFocus = _videoFocus == math.min(3, posts.length) + 1;
    final biliFocus = _videoFocus != null && !ytFocus;
    return Padding(
      padding: const EdgeInsets.only(top: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onTap: () => _goVideo(),
                  child: Text(
                    _videoFailed
                        ? '哔哩哔哩暂不可用，按确定重试'
                        : posts.isEmpty
                        ? '哔哩哔哩暂无匹配'
                        : '视频  ·  哔哩哔哩',
                    style: type(16, bold: true, color: biliFocus ? Colors.white : muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              GestureDetector(
                onTap: _goYouTube,
                child: TvLift(
                  focused: ytFocus,
                  radius: 14,
                  child: TvGlass(
                    radius: 14,
                    bright: ytFocus,
                    tint: ytFocus ? Colors.white : const Color(0x88232930),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                    child: Text('在 YouTube 搜索', style: type(13, bold: true, color: ytFocus ? ink : Colors.white)),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, post) in posts.take(3).indexed)
                Padding(
                  padding: const EdgeInsets.only(right: 11),
                  child: SizedBox(
                    width: 145,
                    height: 111,
                    child: VideoTile(
                      post: post,
                      focused: _videoFocus == i,
                      compact: true,
                      onTap: () => _goVideo(i + 1),
                    ),
                  ),
                ),
              if (posts.isNotEmpty)
                GestureDetector(
                  onTap: () => _goVideo(),
                  child: TvLift(
                    focused: _videoFocus == math.min(3, posts.length),
                    child: const SizedBox(width: 44, height: 80, child: Icon(TvIcons.chevron_right_rounded)),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  void _updateFocus(VoidCallback move) {
    if (_videoFocus != null || _result != null || _choosingName) {
      setState(move);
      return;
    }
    move();
    if (_result != null || _videoFocus != null) {
      setState(() {});
    } else {
      // A keyboard-only move must not build or paint the poster wall.
      _keyboardChanges.value++;
    }
  }

  LogicalKeyboardKey? _pressed;
  static const _accept = [
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.gameButtonA,
    LogicalKeyboardKey.select,
  ];

  void _cancelPress() {
    _pressed = null;
    _hold.cancel();
  }

  late List<Work> _hits = _find('');
  int _revision = -1;
  TrialScene? _underVoice;
  String? _searchTrace;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _revision = widget.library.catalogRevision;
    _networkEnabled = widget.library.networkSearch;
    _profile = widget.library.member;
    if (widget.overlay != null) {
      _underVoice = TrialFrames.enter(TrialScene.voice);
      _hits = [];
      widget.library.addListener(_revalidate);
      WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
    } else if (_active) {
      unawaited(_checkCloud());
    }
  }

  String get _target =>
      widget.videoOnly && _private == null
          ? widget.youtube
              ? 'YouTube 视频'
              : 'B 站视频'
          : widget.library.kids || _private != null
          ? '片名'
          : '片名或歌名';

  Future<void> _checkCloud() async {
    final profile = _profile;
    final check = ++_cloudCheck;
    if (!widget.library.kids) unawaited(_checkPair(profile, check));
    if (_active && !widget.library.kids && _canSubmit) unawaited(warmSearchTitles());
    if (widget.library.member != '家庭') return;
    final linked = await _available(widget.engine.privateAvailable);
    if (mounted &&
        check == _cloudCheck &&
        _active &&
        profile == _profile &&
        !widget.library.kids &&
        _hasCloud != linked) {
      setState(() {
        _hasCloud = linked;
        if (!linked && _private != null) _resetScope();
        if (_col >= _width(_row)) {
          _cancelPress();
          _col = _width(_row) - 1;
        }
      });
    }
  }

  Future<bool> _available(Future<bool> Function() read) async {
    try {
      return await read();
    } on Object {
      return false;
    }
  }

  Future<void> _checkPair(String profile, int check) async {
    final linked = await _available(() => widget.engine.paired(profile));
    if (mounted && check == _cloudCheck && _active && profile == _profile && _hasPair != linked) {
      setState(() {
        _hasPair = linked;
        if (!linked) _clearAssist();
      });
      if (linked) _maybeAssist();
    }
  }

  void _clearAssist() {
    _resumeSaveHold?.cancel();
    _resumeSaveHold = null;
    _order = null;
    _queuedFilm = null;
    _clueDelay?.cancel();
    _filmRequest = null;
    _lookupToken++;
    _looking = false;
    _hintIndex = null;
    _suggestions = const [];
    _aiNote = null;
    _submitted = false;
  }

  void _showChoices() {
    _cancelPress();
    _waiting = false;
    _result = null;
    _hintIndex = 0;
    _notice = null;
  }

  void _acceptHint(TitleHint item) {
    if (!(_findingFilm ? _allowed : _canLookup) || !_choosingName || !_suggestions.contains(item)) return;
    if (_listening) {
      _handled = 'screen';
      _mic?.localResponse();
    }
    if (_order case final order?) {
      _saveTitle(order, item);
      return;
    }
    _setQuery(item.title, submit: true, hint: item);
  }

  // Only an explicitly submitted, finished, empty search can start an
  // automatic attempt. Partial, failed and already disambiguated lookups
  // never cascade. Input previews and the private scope cannot opt in.
  void _maybeAssist() {
    if (!_eligibleMiss || !_canLookup || _opening || _listening || !(ModalRoute.isCurrentOf(context) ?? false)) {
      return;
    }
    final job = _job;
    if (job != null && (job.page == 0 || job.busy || (job.total > 0 && job.failed >= job.total))) return;
    unawaited(_lookup(automatic: true));
  }

  Future<void> _lookup({bool automatic = false}) async {
    if (!_canLookup || _opening) return;
    if (_suggestions.isNotEmpty) {
      setState(_showChoices);
      return;
    }
    final query = _query.trim();
    final owner = _profile;
    final intent = _intent;
    final token = ++_lookupToken;
    final ready = !automatic || _waiting;
    _filmStage = 'local';
    setState(() {
      _cancelPress();
      if (widget.overlay != null) _closeTimer?.cancel();
      _looking = true;
      _notice = _aiNote = null;
      _submitted = false;
      _waiting = false;
    });
    bool valid() =>
        mounted &&
        _active &&
        token == _lookupToken &&
        _profile == owner &&
        owner == widget.library.member &&
        !widget.library.kids &&
        _private == null &&
        widget.library.networkSearch &&
        _query.trim() == query;
    final started = TvMotion.beginImage();
    try {
      final items = await widget.engine.movies({'query': query}, owner, valid, (phase) {
        if (valid() && _filmStage != phase) setState(() => _filmStage = phase);
      });
      if (!valid()) return;
      TvMotion.searchTiming(SearchTiming.assist, started, count: items.length, trace: _searchTrace);
      setState(() {
        _looking = false;
        if (items.isEmpty) {
          _aiNote = 'AI 未找到匹配片名，试试其他写法';
          return;
        }
        _suggestions = List.unmodifiable(items.take(5));
        // If the user has already navigated, the result remains available
        // from the keyboard. Never change an active card or a held button.
        if (ready &&
            intent == _intent &&
            _result == null &&
            _pressed == null &&
            (ModalRoute.isCurrentOf(context) ?? false) &&
            _focus.hasFocus) {
          _showChoices();
        }
      });
    } on Object catch (error) {
      if (!valid()) return;
      TvMotion.searchTiming(SearchTiming.assist, started, status: Trial.failure(error), trace: _searchTrace);
      setState(() {
        _looking = false;
        _aiNote = switch (error) {
          TimeoutException() => 'AI 查名超时，长按「搜索」重试',
          TitleLookupIncomplete() => 'AI 没能查完，长按「搜索」重试',
          _ => 'AI 暂不可用，请检查家庭电脑',
        };
      });
    } finally {
      if (valid() && widget.overlay != null) _linger();
    }
  }

  void _resetScope([PrivateSearchProvider? provider]) {
    _cancel();
    _private = provider;
    _query = '';
    _confirmed = null;
    _result = null;
    _waiting = false;
    _row = _col = 0;
    _notice = null;
    _hits = _find('');
  }

  Future<void> _toggleCloud() async {
    if (!_showCloud || !_active) return;
    if (_private != null) {
      setState(() => _resetScope());
      return;
    }
    _cancel();
    final epoch = _epoch;
    bool valid() => mounted && _active && _epoch == epoch && _profile == widget.library.member && !widget.library.kids;
    try {
      final provider = await widget.engine.openPrivate();
      if (valid()) setState(() => _resetScope(provider));
    } on Object {
      if (valid()) setState(() => _notice = '网盘暂不可用，请先检查连接');
    }
  }

  List<Work> _find(String query) =>
      widget.engine.search(widget.library, query, privateIndex: _private, localOnly: true, hint: _confirmed).items;

  @override
  void didUpdateWidget(SearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.overlay != null) return;
    if (widget.videoOnly != oldWidget.videoOnly) _resetScope();
    if (_listening && !_allowed) _detachVoice();
    if (_profile != widget.library.member) {
      widget.library.clearQueries();
      _cancelPress();
      _profile = widget.library.member;
      _hasCloud = _hasPair = false;
      _resetScope();
      if (_active) unawaited(_checkCloud());
    }
    if (!oldWidget.active && _active) unawaited(_checkCloud());
    if (_networkEnabled && !widget.library.networkSearch && _private == null) {
      _cancel();
      _notice = null;
      _waiting = false;
      _result = null;
      _hits = _find(_query);
    }
    _networkEnabled = widget.library.networkSearch;
    if (!widget.library.networkSearch || widget.library.kids) _clearAssist();
    if (oldWidget.active && !_active) {
      _cancelPress();
      if (_private != null || widget.videoOnly) {
        _resetScope();
      } else {
        _cancel();
      }
    }
    if (_private != null) return;
    if (_revision != widget.library.catalogRevision) {
      _revision = widget.library.catalogRevision;
      if (widget.library.isSearchUpdate(_job)) return;
      _cancelPress();
      _submitted = false;
      final selected = _result == null ? null : _hits[_result!];
      // A stale session may still contain private results after revocation.
      _debounce?.cancel();
      _job?.close();
      _job = null;
      _hits = _find(_query);
      final next = selected == null ? -1 : _hits.indexWhere((w) => MediaSearch.same(w, selected));
      _result = next < 0 ? null : next;
    } else if (_query.isEmpty &&
        _result == null &&
        (_active && !oldWidget.active || oldWidget.library != widget.library)) {
      _hits = _find('');
    }
  }

  bool _sendingSave = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed || (_order == null && !_sendingSave)) return;
    _intent++;
    if (mounted) {
      setState(() {
        _clearAssist();
        _notice = '已取消';
      });
      _detachVoice();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_underVoice case final previous?) {
      TrialFrames.enter(previous);
    }
    widget.library.removeListener(_revalidate);
    _closeTimer?.cancel();
    _detachVoice();
    _cancel();
    _standalone.dispose();
    _keyboardChanges.dispose();
    _wash?.dispose();
    super.dispose();
  }

  void _leave() {
    if (_embedded) {
      widget.onHeader?.call();
    } else {
      Navigator.pop(context);
    }
  }

  void _back() {
    if (_videoFocus != null) {
      setState(() => _videoFocus = null);
      return;
    }
    if (_listening) {
      if (_looking || _choosingName) _clearAssist();
      _handled = 'exit';
      _mic?.stop();
      return;
    }
    if (voiceResearch.pending) {
      voiceResearch.cancel();
      return;
    }
    _intent++;
    if (_looking || _choosingName) {
      setState(() {
        _cancelPress();
        _clearAssist();
        _notice = null;
      });
      return;
    }
    _cancelPress();
    if (_result != null) {
      setState(() => _result = null);
    } else {
      _leave();
    }
  }

  void _cancel() {
    _clearVideo();
    _cancelPress();
    _epoch++;
    _intent++;
    _spokenQuery = null;
    _clearAssist();
    if (_remoteStarted > 0) {
      TvMotion.searchTiming(SearchTiming.remote, _remoteStarted, status: 'cancel', trace: _searchTrace);
      _remoteStarted = 0;
    }
    _debounce?.cancel();
    _job?.close();
    _job = null;
  }

  void _updateResults() {
    final job = _job;
    if (!mounted || job == null || !_active || widget.library.kids || _opening) return;
    final selected = _result == null ? null : _hits[_result!];
    final list = job.items;
    if (_remoteStarted != 0 && job.remoteHits > 0) {
      TvMotion.searchTiming(SearchTiming.remote, _remoteStarted, count: job.remoteHits, trace: _searchTrace);
      _remoteStarted = 0;
    }
    final index = selected == null ? -1 : list.indexWhere((w) => MediaSearch.same(w, selected));
    setState(() {
      if (selected != null && index < 0) _cancelPress();
      _hits = list;
      if (index >= 0) {
        _result = index;
      } else if (_waiting && list.isNotEmpty) {
        _cancelPress();
        _result = 0;
        _waiting = false;
      } else {
        _result = null;
      }
    });
    _settleSpokenQuery();
  }

  void _setQuery(String query, {bool submit = false, bool preview = false, TitleHint? hint}) {
    if (submit && !_listening && _allowed && widget.overlay == null && widget.onVideo != null) {
      final intent =
          videoIntent(query) ??
          (widget.videoOnly && query.trim().isNotEmpty ? VideoIntent(VideoAction.find, query: query.trim()) : null);
      if (intent != null) {
        widget.onVideo!(intent);
        return;
      }
    }
    if (submit && !_listening && hint == null && _allowed) {
      final request = movieRequest(query);
      if (request != null) {
        _findFilm(request);
        return;
      }
    }
    _cancel();
    _searchTrace = Trial.trace();
    final started = TvMotion.beginImage();
    if (widget.overlay != null) {
      _showing = true;
      _answer = '';
      _heading = query;
    }
    _query = query.characters.take(80).toString();
    _confirmed = hint;
    if (submit && !_listening && _private == null) unawaited(_findVideos(_query.trim(), _epoch));
    final job = widget.engine.search(
      widget.library,
      _query,
      privateIndex: _private,
      localOnly: !submit || !widget.library.networkSearch,
      hint: hint,
    );
    setState(() {
      _notice = null;
      _hits = job.items;
      _result = (submit || preview) && _hits.isNotEmpty ? 0 : null;
      _waiting = submit && _hits.isEmpty;
      _submitted = _waiting && hint == null && _private == null && widget.library.networkSearch;
    });
    if (_active && _query.isNotEmpty) {
      TvMotion.searchTiming(SearchTiming.local, started, count: job.items.length, trace: _searchTrace);
    }
    if (!job.enabled || !_active) {
      _maybeAssist();
      return;
    }
    _job = job;
    _remoteStarted = started;
    _debounce = Timer(Duration.zero, () => unawaited(_fetch(job)));
  }

  int _remoteStarted = 0;

  Future<void> _fetch(SearchSession<Work> job) async {
    try {
      await job.next(_updateResults);
    } on Object catch (e) {
      if (job == _job && _remoteStarted > 0) {
        TvMotion.searchTiming(SearchTiming.remote, _remoteStarted, status: Trial.failure(e), trace: _searchTrace);
        _remoteStarted = 0;
      }
      if (mounted && _active && job == _job) {
        _submitted = false;
        _settleSpokenQuery(failed: true);
        if (_hits.isEmpty) setState(() => _notice = '联网搜索暂不可用，请稍后再试');
      }
      return;
    }
    if (!mounted || job != _job || !_active) return;
    if (_remoteStarted > 0) {
      TvMotion.searchTiming(
        SearchTiming.remote,
        _remoteStarted,
        status: job.remoteHits > 0 ? 'ok' : 'skip',
        count: job.remoteHits,
        trace: _searchTrace,
      );
      _remoteStarted = 0;
    }
    _maybeAssist();
  }

  Future<void> _input() async {
    final epoch = _epoch;
    final value = await showDialog<String>(
      context: context,
      builder:
          (ctx) => Dialog(
            backgroundColor: Colors.transparent,
            elevation: 0,
            child: SizedBox(
              width: 420,
              child: TvGlass(
                tint: const Color(0xe6171b25),
                padding: const EdgeInsets.all(24),
                child: TextFormField(
                  initialValue: _query,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  style: type(18, color: ink),
                  cursorColor: ink,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white,
                    hintText: '输入$_target或拼音首字母',
                    hintStyle: type(16, color: const Color(0xff565860)),
                    prefixIcon: const Icon(TvIcons.search_rounded, color: ink),
                    border: const OutlineInputBorder(
                      borderSide: BorderSide.none,
                      borderRadius: BorderRadius.all(Radius.circular(28)),
                    ),
                  ),
                  onFieldSubmitted: (s) => Navigator.pop(ctx, s.trim()),
                ),
              ),
            ),
          ),
    );
    if (mounted && _active && epoch == _epoch && value != null) _setQuery(value, submit: true);
  }

  Future<void> _phone() async {
    final epoch = _epoch;
    final value = await phoneInput(context, title: '扫码输入$_target');
    if (mounted && _active && epoch == _epoch && value != null) _setQuery(value, preview: true);
  }

  Timer? _closeTimer;
  bool _showing = false, _choosing = false, _executing = false, _leaving = false;
  String _heading = '', _answer = '', _screenStatus = 'unavailable', _rawSpeech = '';
  List<Work>? _spokenItems;
  List<Work> get _visible => _showing ? _hits : widget.overlay?.items ?? _hits;

  void _revalidate() {
    if (!_allowed) {
      _clearAssist();
      _detachVoice();
    }
  }

  bool get _currentOverlay => mounted && !_leaving && _allowed && (ModalRoute.isCurrentOf(context) ?? false);

  Future<void> _boot() async {
    if (!_currentOverlay) return;
    try {
      await widget.overlay!.player?.suspend();
    } on Object {
      if (_currentOverlay) _finish('暂时无法暂停播放，请稍后再试', 1900);
      return;
    }
    if (_currentOverlay) await _voice();
  }

  void _finish(String answer, int delay) {
    if (!mounted || _leaving) return;
    _closeTimer?.cancel();
    setState(() {
      _answer = answer;
      _showing = false;
      _notice = null;
    });
    _closeTimer = Timer(Duration(milliseconds: delay), () {
      if (_currentOverlay) Navigator.of(context).pop();
    });
  }

  // The final transcript owns the action. Model tool calls can only
  // observe the same decision, never start a second query or guess S01E01.
  SpokenRequest? _spokenQuery;
  bool _needsEpisode = false;
  bool get _searching => _job != null && (_job!.page == 0 || _job!.busy);
  bool get _offlineSearch => (_job?.total ?? 0) > 0 && _job!.remoteHits == 0 && _job!.failed >= _job!.total;
  String get _emptyMessage =>
      _searching
          ? '正在搜索…'
          : _offlineSearch
          ? '联网搜索暂不可用，请稍后再试'
          : (_job?.failed ?? 0) > 0
          ? '部分来源未响应，其他来源暂无匹配'
          : '没有找到匹配的影片';

  // Only the current screen owns this short-lived conversation. A refresh
  // never changes the meaning of an ordinal from an earlier utterance.
  Data? _filmRequest;
  Timer? _clueDelay;
  String _filmStage = 'local';
  bool get _findingFilm => _filmRequest != null;
  String get _filmWait => switch (_filmStage) {
    'codex' => 'AI 正在核实线索，可能需要一两分钟 · 返回取消',
    'sources' => '正在核对影视资料 · 返回取消',
    _ => '正在找片 · 返回取消',
  };

  void _findFilm(Data request, {bool voice = false, _VoiceOrder? order}) {
    if (!_allowed || _opening || _leaving) return;
    _cancel();
    final token = ++_lookupToken;
    final member = _profile;
    _filmRequest = request;
    _order = order;
    _filmStage = 'local';
    _searchTrace = Trial.trace();
    _closeTimer?.cancel();
    _needsEpisode = false;
    if (voice) {
      _handled = order == null ? 'movie' : 'screen';
      _screenStatus = 'pending';
      _mic?.localResponse();
    }
    setState(() {
      _showing = true;
      _heading = _answer = '';
      _notice = null;
      _confirmed = null;
      _query = voice ? '' : request['query'] as String;
      _waiting = false;
      _looking = true;
      _hits = [];
      _result = null;
    });
    bool valid() =>
        mounted &&
        token == _lookupToken &&
        _allowed &&
        _profile == member &&
        !_leaving &&
        (ModalRoute.isCurrentOf(context) ?? false);
    Future<void> submit(Data input) async {
      _clueDelay = null;
      if (!valid()) return;
      final started = TvMotion.beginImage();
      try {
        if (order != null) {
          final binding = await order.destination;
          if (!valid()) return;
          if (binding == null) {
            _saveFeedback('请先登录夸克网盘并连接家庭电脑');
            return;
          }
        }
        final candidates = await widget.engine.movies(input, member, valid, (phase) {
          if (valid() && _filmStage != phase) setState(() => _filmStage = phase);
        });
        if (!valid()) return;
        final items = order == null ? candidates : candidates.where(order.request.accepts).toList();
        TvMotion.searchTiming(SearchTiming.assist, started, count: items.length, trace: _searchTrace);
        if (order != null && candidates.length == 1 && items.length == 1 && order.request.unambiguous(items.single)) {
          _saveTitle(order, items.single);
          return;
        }
        setState(() {
          _looking = false;
          _filmRequest = input;
          _screenStatus = items.isEmpty ? 'empty' : 'ambiguous';
          if (items.isEmpty) {
            _order = null;
            _notice = _aiNote = order == null ? '还不能确定，记得演员或哪一幕吗？' : '还不能确定是哪一部，未保存。请再说一条剧情线索';
          } else {
            _suggestions = List.unmodifiable(items.take(5));
            _showChoices();
          }
        });
        if (voice && _voiceActive) {
          _mic?.outcome('search', _screenStatus, items.isEmpty ? 'no_match' : 'suggestion', items.length);
          if (items.isEmpty) _mic?.say('还记得演员或者哪一幕吗');
        }
      } on Object catch (e) {
        if (!valid()) return;
        TvMotion.searchTiming(SearchTiming.assist, started, status: Trial.failure(e), trace: _searchTrace);
        setState(() {
          _looking = false;
          _screenStatus = 'failed';
          _order = null;
          _notice = _aiNote = e is TitleLookupIncomplete || e is TimeoutException ? '没有查完，请再试一次' : '家庭电脑暂不可用，仍可按片名搜索';
        });
        if (voice && _voiceActive) _mic?.outcome('search', 'failed', 'connection', 0);
      } finally {
        if (valid() && widget.overlay != null) _linger();
      }
    }

    if (voice && _listening && order == null) {
      // One search only, whether the model supplies its structured clues or not.
      _queuedFilm = submit;
      _clueDelay = Timer(const Duration(milliseconds: 450), () => _submitFilm(request));
    } else {
      unawaited(submit(request));
    }
  }

  Future<void> Function(Data)? _queuedFilm;
  void _submitFilm(Data data) {
    final submit = _queuedFilm;
    _clueDelay?.cancel();
    _queuedFilm = null;
    if (submit != null) unawaited(submit(data));
  }

  bool _filmTurn(String text) {
    if (_findingFilm && RegExp(r'^(取消|取消查找|别查了|停止查找|取消查询|返回)$').hasMatch(_heard)) {
      _mic?.localResponse();
      _handled = 'screen';
      _screenStatus = 'cancelled';
      setState(() {
        _clearAssist();
        _notice = '已取消';
      });
      return true;
    }
    if (_choosingName) {
      final cmd = parseVoiceCommand(text);
      final ordinal = cmd?.index ?? 0;
      if (cmd?.action == VoiceAction.play && (ordinal > 0 || RegExp(r'^(就这个|播放这个|看这个|就这部|就它了)$').hasMatch(_heard))) {
        final choice = _suggestions.elementAtOrNull(ordinal > 0 ? ordinal - 1 : _hintIndex!);
        if (choice == null || !_allowed) {
          _handled = 'screen';
          _screenStatus = 'ambiguous';
          _mic?.localResponse();
          return true;
        }
        _startSpokenQuery(
          SpokenRequest(choice.title, play: true, season: cmd!.season, episode: cmd.episode),
          hint: choice,
        );
        return true;
      }
    }
    final control = parseVoiceCommand(text);
    if (control != null && control.action != VoiceAction.clarify && !_findingFilm) return false;
    if (_findingFilm && !_choosingName && control?.action == VoiceAction.play && (control?.index ?? 0) > 0) {
      _mic?.localResponse();
      _handled = 'screen';
      _screenStatus = 'denied';
      return true;
    }
    final request = movieRequest(text, previous: _filmRequest, visible: _suggestions);
    if (request != null) {
      _findFilm(request, voice: true);
      return true;
    }
    if (_findingFilm && (_looking || _choosingName) && control != null) {
      _mic?.localResponse();
      _handled = 'screen';
      _screenStatus = 'denied';
      return true;
    }
    return false;
  }

  void _startSpokenQuery(SpokenRequest request, {TitleHint? hint}) {
    _mic?.localResponse();
    _handled = request.play ? 'play' : 'search';
    _setQuery(request.title, submit: true, hint: hint);
    _spokenQuery = request;
    _needsEpisode = request.latestIssue || request.episode > 0;
    // Start the actual page before a fast local hit hands its session
    // to the player. Otherwise dialog disposal cancels the zero-delay job.
    final job = _job;
    if (job != null && job.page == 0) {
      _debounce?.cancel();
      unawaited(_fetch(job));
    } else {
      _settleSpokenQuery();
    }
  }

  void _cancelSpokenQuery() {
    if (_spokenQuery == null) return;
    _spokenQuery = null;
    _screenStatus = 'cancelled';
    _mic?.outcome(_handled, 'cancelled', 'interrupt', _hits.length);
  }

  void _settleSpokenQuery({bool failed = false}) {
    final request = _spokenQuery;
    if (request == null || !_voiceActive || _choosing || _opening) return;
    final waiting = !failed && _searching;
    final matches =
        request.play || request.latestIssue
            ? _hits.where((w) => w.privatePath == null && exactSpokenTitle(w, request.title)).toList()
            : const <Work>[];
    final match = matches.singleOrNull;
    final slot =
        match == null
            ? null
            : request.latestIssue
            ? latestMainIssue(match)
            : voiceEpisode(match, request.season, request.episode);
    final ready = match != null && ((!request.latestIssue && request.episode == 0) || slot != null);
    // A unique library hit is immediately usable. For online-only hits,
    // keep the cards selectable but let other sites finish disambiguating.
    if (waiting &&
        !(ready &&
            !request.latestIssue &&
            _job!.page == 1 &&
            _job!.remoteHits == 0 &&
            widget.library.resolve(match) != null)) {
      final status = _hits.isNotEmpty && !request.play ? 'ok' : 'pending';
      if (_screenStatus != status) {
        _screenStatus = status;
        _mic?.outcome(_handled, status, status == 'ok' ? 'matched' : 'searching', _hits.length);
      }
      return;
    }
    _spokenQuery = null;
    void finish(String status, String reason, [String? notice]) {
      _screenStatus = status;
      _mic?.outcome(_handled, status, reason, _hits.length);
      if (notice != null) setState(() => _notice = notice);
    }

    if (ready) {
      finish('ok', 'selected');
      setState(() => _result = _hits.indexOf(match));
      unawaited(_choose(match, slot));
      return;
    }
    if (_hits.isEmpty) {
      final suggestions = _nearbyTitles(request.title);
      if (suggestions.isNotEmpty) {
        setState(() {
          _hits = suggestions;
          _result = 0;
          _waiting = _submitted = false;
        });
        finish('ambiguous', 'suggestion', '你是不是想找这些？请选一部');
      } else if (failed || _offlineSearch) {
        finish('failed', 'connection');
      } else {
        finish('empty', 'no_match');
      }
    } else if (request.latestIssue) {
      finish('ambiguous', 'episode', '没能确认最新正片，请选一期');
    } else if (!request.play) {
      finish('ok', 'matched');
    } else if (match != null) {
      finish('ambiguous', 'episode', '未能唯一确认这一集，请手动选集');
    } else {
      finish('ambiguous', matches.isEmpty ? 'uncertain' : 'multiple', '请说第几个，或用遥控器选择');
    }
  }

  // One-character ASR slips are suggestions only. The local initials key
  // is never sent to sites and is never sufficient evidence to auto-play.
  List<Work> _nearbyTitles(String title) {
    if (!RegExp(r'^[\u3400-\u9fff]{3,16}$').hasMatch(title)) return const [];
    final key = titleInitials(title);
    if (key.length != title.length) return const [];
    bool close(String name) {
      if (name.length != title.length) return false;
      var errors = 0;
      for (var i = 0; i < title.length; i++) {
        if (name[i] != title[i] && ++errors > 1) return false;
      }
      return errors == 1 && matchesInitials(name, key);
    }

    return widget.library
        .search(key)
        .where(
          (w) =>
              !w.isMusic &&
              w.privatePath == null &&
              [w.title, w.displayTitle, w.original, ...?w.online?.aliases].any(close),
        )
        .take(4)
        .toList();
  }

  Future<void> _choose(Work item, int? slot) async {
    if (_choosing || _executing || !_allowed || item.privatePath != null) return;
    _cancelSpokenQuery();
    // Do not silently fall through to episode 1 when the requested issue was
    // missing, ambiguous, or the search was interrupted by the remote.
    final needsDetails = _needsEpisode && slot == null;
    if (widget.overlay == null) return _select(item, play: !needsDetails, episode: slot);
    void handoff(Work work) {
      if (needsDetails) {
        widget.onOpen(work);
      } else {
        widget.onVoicePlay!(work, slot);
      }
    }

    if (!_currentOverlay) return;
    _choosing = true;
    _closeTimer?.cancel();
    _mic?.stop();
    final known = widget.library.resolve(item);
    if (_job == null && known != null) {
      handoff(item);
      return;
    }
    final intent = _intent;
    // Keep the selected public page alive after the dialog closes. It has
    // a bounded provider timeout and the existing profile and revision guard.
    var handedOff = false;
    final job = _job;
    try {
      final selected = await widget.engine.select(
        widget.library,
        item,
        () => handedOff || (_currentOverlay && intent == _intent),
        session: job,
      );
      if (!_currentOverlay || intent != _intent) return;
      if (selected != null) {
        if (slot != null && selected.online != item.online) {
          final old = item.online!.episodes[slot];
          final matches = selected.online?.episodes.indexed.where((e) => e.$2.name == old.name).toList();
          if (matches == null || matches.length != 1) {
            _finish('未能唯一确认这一集，请手动选集', 2000);
            return;
          }
          slot = matches.single.$1;
        }
        if (job != null && selected.online != null && job.enabled) {
          handedOff = true;
          _job = null;
        }
        handoff(selected);
        return;
      }
    } on Object {
      // Never include an untrusted URL or private exception in the overlay.
    }
    if (_currentOverlay) _finish('这部影片暂时不能打开', 1800);
  }

  void _respond(String text, {String status = 'ok', String? heading}) {
    _screenStatus = status;
    setState(() {
      _answer = text;
      _notice = null;
      if (heading != null) _heading = heading;
    });
  }

  Future<void> _command(VoiceCommand command, List<Work> snapshot) async {
    if (!_voiceActive || _executing || _choosing) return;
    final target = widget.overlay!;
    final player = target.player;
    final action = command.action;
    final index = command.index;
    final lib = widget.library;
    final selected =
        index > 0
            ? snapshot.elementAtOrNull(index - 1)
            : _showing
            ? _hits.elementAtOrNull(_result ?? 0)
            : target.work;
    final original = !_showing && index == 0;
    if (action == VoiceAction.recent ||
        (original &&
            action == VoiceAction.resume &&
            player == null &&
            (selected == null || lib.position(selected) <= Duration.zero && !selected.continuing))) {
      final choices = resumableVoiceItems(lib, yesterday: command.yesterday);
      if (choices.isEmpty) {
        _respond(command.yesterday ? '昨天没有可续看的记录' : '暂无可续看的影片', status: 'unavailable');
      } else if (choices.length == 1) {
        await _choose(choices.single, null);
      } else {
        _cancel();
        _showing = true;
        _hits = choices;
        _result = 0;
        _waiting = false;
        _respond('想接着看哪一部？', status: 'ambiguous', heading: '昨天看过');
      }
      return;
    }
    if (action == VoiceAction.clarify ||
        (index > 0 && (selected == null || !_visible.any((w) => w.id == selected.id)))) {
      _respond('请说清片名、序号或季集', status: 'ambiguous');
      return;
    }
    if (action == VoiceAction.synopsis || action == VoiceAction.progress) {
      final title = selected?.displayTitle ?? (original ? target.title : null);
      final info =
          action == VoiceAction.progress
              ? (original ? target.progress : null) ?? (selected == null ? null : voiceProgress(lib, selected))
              : (original ? target.synopsis : null) ?? selected?.summary;
      final available = info != null && info.trim().isNotEmpty;
      _respond(
        available
            ? info
            : title == null
            ? '请先选中一部影片'
            : action == VoiceAction.progress
            ? '没有观看记录'
            : '暂无简介',
        heading: title,
        status: available ? 'ok' : 'unavailable',
      );
      return;
    }
    if (action == VoiceAction.similar) {
      final peers = selected == null ? <Work>[] : voicePeers(lib, selected);
      if (peers.isEmpty) {
        _respond(selected == null ? '请先选中一部影片' : '片库中暂无相似影片', status: 'unavailable');
        return;
      }
      _cancel();
      _showing = true;
      _hits = peers;
      _result = 0;
      _waiting = false;
      _respond('', heading: '相似影片');
      return;
    }
    if (player != null && (original || (action != VoiceAction.play && action != VoiceAction.resume))) {
      _executing = true;
      _screenStatus = 'pending';
      String response;
      final mic = _mic;
      var failed = false;
      try {
        response = await player.execute(command);
      } on Object {
        failed = true;
        response = '播放操作未完成';
      }
      mic?.controlled(
        command.action.index,
        !_currentOverlay
            ? 'cancel'
            : failed
            ? 'error'
            : 'ok',
      );
      if (!_currentOverlay) return;
      _silentExit = true;
      _mic?.stop();
      _finish(response, 1150);
      return;
    }
    if (action != VoiceAction.play && action != VoiceAction.resume) {
      _respond('播放影片时可以这样说', status: 'unavailable');
      return;
    }
    final item = selected ?? (original && action == VoiceAction.resume ? lib.recent.firstOrNull : null);
    if (item == null || item.privatePath != null) {
      _respond('请先选中一部影片', status: 'ambiguous');
      return;
    }
    final slot =
        command.episode > 0
            ? voiceEpisode(item, command.season, command.episode)
            : original && action == VoiceAction.play
            ? target.episodeIndex
            : null;
    if (command.episode > 0 && slot == null) {
      _respond('未能唯一确认这一集，请手动选集', status: 'ambiguous');
      return;
    }
    await _choose(item, slot);
  }

  void _linger() {
    if (_listening || !_showing || _choosing || _executing || _looking) return;
    _closeTimer?.cancel();
    _closeTimer = Timer(const Duration(seconds: 45), () {
      if (_currentOverlay) Navigator.of(context).pop();
    });
  }

  KeyEventResult _overlayKey(FocusNode node, KeyEvent event) {
    _linger();
    if (_choosingName && _order != null && event.logicalKey == LogicalKeyboardKey.contextMenu) {
      if (event is KeyDownEvent && !_listening && !event.synthesized) {
        _resumeSaveHold?.cancel();
        _resumeSaveHold = Timer(const Duration(milliseconds: 600), () {
          if (_currentOverlay && _focus.hasFocus && _choosingName && _order != null && !_listening) {
            unawaited(_voice());
          }
        });
      } else if (event is KeyUpEvent) {
        _resumeSaveHold?.cancel();
      }
      return KeyEventResult.handled;
    }
    if (_choosingName || _looking && _findingFilm) return _keys(node, event);
    if (event is KeyUpEvent) return KeyEventResult.handled;
    final key = event.logicalKey;
    final items = _showing && _hits.isNotEmpty;
    if (items && _result != null) _result = _result!.clamp(0, _hits.length - 1);
    _cancelSpokenQuery();
    if (items && (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight)) {
      final dx = key == LogicalKeyboardKey.arrowLeft ? -1 : 1;
      setState(() => _result = ((_result ?? 0) + dx).clamp(0, _hits.length - 1));
    } else if (event is KeyDownEvent) {
      if (items && _accept.contains(key)) {
        unawaited(_choose(_hits[_result ?? 0], null));
      } else if (_accept.contains(key) ||
          const [
            LogicalKeyboardKey.escape,
            LogicalKeyboardKey.contextMenu,
            LogicalKeyboardKey.goBack,
            LogicalKeyboardKey.browserBack,
            LogicalKeyboardKey.voiceDial,
          ].contains(key)) {
        Navigator.of(context).pop();
      }
    }
    return KeyEventResult.handled;
  }

  Widget _overlay() {
    final target = widget.overlay!;
    // The card and the live transcript already identify a spoken title.
    // Keep contextual headings for answers, a list category or an empty search.
    final heading =
        _choosingName || (_showing && _hits.isNotEmpty && _answer.isEmpty && _heading == _query)
            ? ''
            : _heading.isNotEmpty
            ? _heading
            : _answer.isNotEmpty
            ? target.work?.displayTitle ?? target.title ?? ''
            : '';
    return PopScope<Object?>(
      onPopInvokedWithResult: (popped, _) {
        if (!popped) return;
        _leaving = true;
        _intent++;
        _closeTimer?.cancel();
        _detachVoice();
      },
      child: Focus(
        autofocus: true,
        focusNode: _focus,
        onKeyEvent: _overlayKey,
        child: VoiceOverlay(
          mic: _mic,
          heading: heading,
          choices: _choosingName ? _results() : null,
          message:
              _looking
                  ? _filmWait
                  : _choosingName
                  ? ''
                  : _aiNote ??
                      (_answer.isNotEmpty
                          ? _answer
                          : _notice ??
                              (_showing && _hits.isEmpty
                                  ? _emptyMessage
                                  : !_showing && _mic == null && !_leaving
                                  ? '正在准备语音…'
                                  : '')),
          items: _showing ? _hits : const [],
          cursor: _result ?? 0,
          itemBuilder: _hit,
        ),
      ),
    );
  }

  VoiceSession? _mic;
  bool get _listening => _mic != null;
  bool _silentExit = false;
  String _heard = '', _handled = '';
  Timer? _previewTimer;
  int _utterance = 0;
  bool get _allowed =>
      _active &&
      _private == null &&
      !widget.library.kids &&
      widget.library.networkSearch &&
      widget.library.member == _profile;
  bool get _voiceActive => mounted && _listening && _allowed && (ModalRoute.of(context)?.isCurrent ?? false);

  void _detachVoice() {
    _silentExit = true;
    _previewTimer?.cancel();
    _mic?.stop();
    _silentExit = false;
  }

  Future<void> _voice() async {
    if (_listening) {
      _mic?.stop();
      return;
    }
    if (!_allowed) {
      setState(
        () =>
            _notice =
                widget.library.kids
                    ? '儿童档案不能使用云端语音'
                    : _private != null
                    ? '请先返回公开搜索'
                    : '请先允许联网搜索',
      );
      return;
    }
    if (widget.overlay == null && VoiceHost.invoke(context, _focus)) return;
    _cancelPress();
    if (_order == null || !_choosingName) {
      _clearAssist();
    } else {
      _closeTimer?.cancel();
    }
    _heard = _handled = '';
    late final VoiceSession mic;
    _warmTitle = null;
    _utterance++;
    bool current() => identical(_mic, mic) && _voiceActive;
    mic = widget.voiceFactory(
      _profile,
      current,
      (kind, text) {
        if (current()) _speech(kind, text);
      },
      (name, args) async => current() ? _voiceTool(name, args) : {'status': 'stale'},
      (error) {
        if (!identical(_mic, mic)) return;
        _utterance++;
        _spokenQuery = null;
        _previewTimer?.cancel();
        _mic = null;
        if (error != null && _order != null) _clearAssist();
        if (error == null && _queuedFilm != null && _filmRequest != null && mounted && !_silentExit) {
          _submitFilm(_filmRequest!);
        }
        voiceResearch.speak = null;
        if (!mounted || _silentExit) return;
        setState(() {
          _notice = error;
          _cancelPress();
        });
        if (widget.overlay != null) {
          if (!_choosing && error == null && _showing && _handled != 'exit') {
            _linger();
            if (_submitted && _hits.isEmpty) unawaited(_checkPair(_profile, _cloudCheck));
          } else if (!_choosing) {
            _finish(error ?? _answer, error == null ? 0 : 2100);
          }
          return;
        }
        if (error == null && (_handled == 'search' || _handled == 'play') && _heard.isNotEmpty) _maybeAssist();
      },
    );
    setState(() {
      _mic = mic;
      _notice = null;
    });
    mic.screenContext = widget.overlay != null;
    voiceResearch.speak = mic.say;
    await mic.start();
  }

  _VoiceOrder? _order;
  Timer? _resumeSaveHold;
  VoiceSaves get _saves => widget.voiceSaves ?? WatchHub.of(widget.library).voiceSaves;
  _VoiceOrder _bindOrder(VoiceAcquisition request) => (
    request: request,
    destination: _saves.destination(_mic?.pairedGrant).catchError((Object _) => null),
  );

  void _saveFeedback(String message) {
    if (!mounted || _leaving) return;
    _mic?.localResponse();
    _handled = 'screen';
    setState(() {
      _clearAssist();
      _notice = message;
      _answer = '';
      _heading = '';
      _showing = true;
      _hits = [];
      _result = null;
    });
    _linger();
  }

  void _saveTitle(_VoiceOrder order, TitleHint item) {
    if (!_currentOverlay || _executing || _choosing || !order.request.accepts(item)) return;
    final r = order.request;
    if (item.series && (r.season == 0 || r.episode == 0)) {
      _mic?.localResponse();
      _handled = 'screen';
      setState(() {
        _order = order;
        _filmRequest = r.lookup;
        _suggestions = [item];
        _looking = false;
        _showChoices();
      });
      _linger();
      return;
    }
    final owner = _profile;
    _sendingSave = _executing = true;
    _handled = 'screen';
    _screenStatus = 'pending';
    _mic?.localResponse();
    _closeTimer?.cancel();
    _cancel();
    final ticket = _intent;
    bool valid() =>
        _currentOverlay &&
        ticket == _intent &&
        owner == _profile &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    setState(() {
      _notice = '正在提交《${item.title}》';
      _answer = _heading = '';
      _result = null;
      _showing = true;
      _hits = [];
    });
    unawaited(() async {
      var message = '请先登录夸克网盘';
      try {
        final destination = await order.destination;
        if (!valid()) return;
        if (destination != null) {
          message = await _saves.submit(destination, item.title, item.year, r.season, r.episode, valid);
        }
      } on Object {
        message = '这次没有提交成功，请稍后再试';
      } finally {
        _sendingSave = _executing = false;
        if (valid()) {
          _detachVoice();
          if (widget.overlay == null) {
            setState(() => _notice = message);
          } else {
            _finish(message, 2600);
          }
        }
      }
    }());
  }

  /// Only called on the final transcript, before any provider tool can
  /// convert a selection into playback. "第二个" refers to the frozen cards.
  bool _acquireTurn(String raw) {
    if (!_allowed || widget.overlay?.allowed == false || widget.videoOnly) return false;
    final text = VoiceAcquisition.clean(raw);
    final existing = _order;
    if (existing != null && _mic?.pairedGrant == null) {
      _saveFeedback('请重新连接家庭电脑');
      return true;
    }
    final cancel = RegExp(r'^(?:取消|停止|别|不用)(?:找片|查找|查询|找源|找了|保存|转存|存了|夸克转存|保存到夸克|存到夸克)?$').hasMatch(text);
    if (existing != null && (cancel || RegExp(r'^(?:返回|算了|不要了|不存了|不用保存了|都不是)$').hasMatch(text))) {
      _saveFeedback('已取消');
      return true;
    }
    if (RegExp(r'^(?:取消夸克转存|取消转存|停止转存|取消找片|夸克转存进度|转存进度|找片进度|保存进度|存到夸克了吗|夸克保存好了吗|保存好了吗)[?]?$').hasMatch(text)) {
      _handled = 'screen';
      _mic?.localResponse();
      final turn = _utterance;
      unawaited(
        _saves.recent(cancel: cancel).catchError((Object _) => '暂时无法查询任务').then((message) {
          if (_voiceActive && _utterance == turn) _saveFeedback(message);
        }),
      );
      return true;
    }
    if (existing != null && _choosingName) {
      final short = RegExp(r'^(?:就|选择?|保存|转存|存|要|把)?(?:第[一二两三四五1-5][个部项条]|这个|这部|它|就它了|就是这部|确认保存|确定|好|好的|可以保存)$');
      final part = RegExp(r'^(?:第[零一二两三四五六七八九十百0-9]+季)?第[零一二两三四五六七八九十百0-9]+[集话]$');
      if (short.hasMatch(text) || part.hasMatch(text)) {
        final index = RegExp(r'第([一二两三四五1-5])[个部项条]').firstMatch(text);
        if (index == null && _suggestions.length > 1) {
          _handled = 'screen';
          _mic?.localResponse();
          return true;
        }
        final choice = _suggestions.elementAtOrNull(index == null ? _hintIndex! : mediaOrdinal(index[1])! - 1);
        if (choice == null) {
          _saveFeedback('请重新指定影片');
          return true;
        }
        var order = existing;
        if (part.hasMatch(text)) {
          final bits = VoiceAcquisition.parse('这部$text存到夸克');
          if (bits == null || !choice.series) {
            _saveFeedback('请确认剧名和集数');
            return true;
          }
          order = (
            request: VoiceAcquisition(
              choice.title,
              kind: 'series',
              season: bits.season > 0 ? bits.season : existing.request.season,
              episode: bits.episode,
            ),
            destination: existing.destination,
          );
        }
        _saveTitle(order, choice);
        return true;
      }
    }

    final request = VoiceAcquisition.parse(raw);
    if (request == null) {
      if (VoiceAcquisition.mentionsWrite(text)) {
        _saveFeedback('未提交保存。请说一部影片或具体季集');
        return true;
      }
      if (existing != null) {
        setState(_clearAssist);
      }
      return false;
    }
    _mic?.localResponse();
    _handled = 'screen';
    if (request.query.isNotEmpty) {
      _findFilm(request.lookup, voice: true, order: _bindOrder(request));
      return true;
    }
    if (_choosingName) {
      final i = request.index > 0 ? request.index - 1 : _hintIndex!;
      final item = _suggestions.elementAtOrNull(i);
      if (item == null) {
        _saveFeedback('请重新指定影片');
        return true;
      }
      if (_suggestions.length > 1 && request.index == 0 && text != '保存这个到夸克' && text != '把这部存到夸克') {
        _saveFeedback('请说清要保存哪一部');
        return true;
      }
      final order = existing != null && request.episode == 0 && request.season == 0 ? existing : _bindOrder(request);
      if (!order.request.accepts(item)) {
        _saveFeedback('请确认片名和季集');
        return true;
      }
      _saveTitle(order, item);
      return true;
    }
    if (_looking) {
      _saveFeedback('请先确认片名');
      return true;
    }
    final shown = _visible;
    final w =
        request.index > 0
            ? shown.elementAtOrNull(request.index - 1)
            : _showing
            ? _hits.elementAtOrNull(_result ?? 0)
            : widget.overlay?.work;
    if (w == null || w.online == null || w.privatePath != null) {
      _saveFeedback('请说片名或描述你记得的剧情');
      return true;
    }
    if (w.online!.episodes.isEmpty) {
      _saveFeedback('请说出要保存的片名和年份');
      return true;
    }
    final slot = mediaSlot(
      w,
      (!_showing && request.index == 0 ? widget.overlay?.episodeIndex : null) ?? w.online!.resumeIndex,
    );
    if (w.year >= 1888 && (slot != null || !w.online!.series)) {
      final selected = TitleHint.parse(<String, dynamic>{
        'title': w.displayTitle,
        'year': w.year,
        'type': w.online!.series ? 'series' : 'movie',
        'aliases': <String>[],
      });
      final exact = VoiceAcquisition(
        w.displayTitle,
        year: w.year,
        season: request.season > 0 ? request.season : slot?.season ?? 0,
        episode:
            request.episode > 0
                ? request.episode
                : request.season > 0
                ? 0
                : slot?.episode ?? 0,
      );
      if (selected == null || !exact.accepts(selected)) {
        _saveFeedback('请先确认影片和集数');
        return true;
      }
      _saveTitle(_bindOrder(exact), selected);
      return true;
    }
    if (slot != null && request.episode == 0 && request.season == 0 && request.index == 0 && widget.overlay != null) {
      _watch(const WatchRequest(WatchAction.saveReady));
      return true;
    }
    _saveFeedback('请说出要保存的片名和年份');
    return true;
  }

  void _watch(WatchRequest req) {
    final target = widget.overlay!;
    final item = _showing ? _hits.elementAtOrNull(_result ?? 0) : target.work;
    if (item == null || item.online == null || !target.allowed) {
      _respond('请先选中一部影片', status: 'ambiguous');
      return;
    }
    final index = (!_showing ? target.episodeIndex : null) ?? item.online!.resumeIndex;
    _executing = true;
    _silentExit = true;
    _mic?.stop();
    final hub = WatchHub.of(widget.library);
    final result = hub.run(item, index, req);
    final background = switch (req.action) {
      WatchAction.rescue || WatchAction.verify => '我去找找，找到后会提醒你',
      WatchAction.cache || WatchAction.automatic || WatchAction.next => '我去准备，你可以继续观看',
      _ => null,
    };
    if (background != null) {
      _finish(background, 1150);
      final member = widget.library.member;
      unawaited(
        result.then((message) {
          if (hub.lib.member == member) hub.feedback(message);
        }),
      );
    } else {
      unawaited(
        result.then((message) {
          if (_currentOverlay) _finish(message, 1550);
        }),
      );
    }
  }

  void _speech(String kind, String text) {
    if (!_voiceActive) return;
    _previewTimer?.cancel();
    if (_sendingSave && (kind == 'interrupt' || kind == 'partial' || kind == 'final')) {
      _intent++;
      _mic?.localResponse();
      _handled = 'screen';
      setState(() => _notice = '已停止提交');
      return;
    }
    if (_executing || _choosing) return;
    _cancelSpokenQuery();
    if (_findingFilm && _looking && (kind == 'interrupt' || kind == 'partial')) {
      final previous = _order == null ? _filmRequest : null;
      setState(() {
        _clearAssist();
        _filmRequest = previous;
        _notice = null;
      });
    }
    if (kind == 'interrupt') {
      _spokenItems = null;
      _submitted = false;
      _utterance++;
      _heard = _handled = '';
      _warmTitle = null;
      return;
    }
    final title = spokenTitle(text);
    if (kind == 'partial') {
      _heard = _handled = '';
      _spokenItems ??= List.of(_visible);
      _utterance++;
      if (title == null || title.length < 2) return;
      _previewTimer = Timer(const Duration(milliseconds: 85), () {
        if (!_voiceActive) return;
        // Warm the local index without changing the visible selection or sending anything.
        final preview = widget.engine.search(widget.library, title, localOnly: true);
        final first = preview.items.firstOrNull;
        if (first != null && exactSpokenTitle(first, title)) _warmTitle = first;
        preview.close();
      });
      return;
    }
    _utterance++;
    _rawSpeech = text;
    _heard = spokenText(text);
    _handled = '';
    _screenStatus = 'unavailable';
    final snapshot = _spokenItems ?? _visible;
    _spokenItems = null;
    if (_acquireTurn(text)) return;
    if (widget.overlay == null && widget.onVideo != null && _allowed) {
      final request =
          videoIntent(text, inVideo: widget.videoOnly) ??
          (widget.videoOnly && title != null ? VideoIntent(VideoAction.find, query: title) : null);
      if (request != null) {
        _handled = 'screen';
        _mic?.localResponse();
        _detachVoice();
        widget.onVideo!(request);
        return;
      }
    }
    if ((widget.overlay?.video?.call(text) ?? false) || (widget.overlay?.music?.call(text) ?? false)) {
      _handled = 'screen';
      _executing = true;
      _silentExit = true;
      _mic?.localResponse();
      _mic?.stop();
      _finish('', 0);
      return;
    }
    if (_filmTurn(text)) return;
    if (widget.overlay == null) {
      final command = parseVoiceCommand(text);
      if (command?.action == VoiceAction.recent || command?.action == VoiceAction.resume) {
        _handled = 'screen';
        _mic?.localResponse();
        final choices = resumableVoiceItems(widget.library, yesterday: command!.yesterday);
        if (choices.length == 1) {
          unawaited(_choose(choices.first, null));
        } else {
          _cancel();
          setState(() {
            _hits = choices;
            _result = choices.isEmpty ? null : 0;
            _waiting = false;
            _notice = choices.isEmpty ? '暂无可续看的影片' : '想接着看哪一部？';
          });
        }
        return;
      }
    }
    if (widget.overlay != null) {
      final discover = exploreIntent(text);
      final desk = WatchHub.of(widget.library).discovery;
      if (discover != null && desk.visible && widget.overlay!.allowed && widget.overlay!.player == null) {
        _handled = 'screen';
        _mic?.localResponse();
        if (discover == 'want' || discover == 'night') {
          final item = _showing ? _hits.elementAtOrNull(_result ?? 0) : widget.overlay!.work;
          final film = desk.find(item);
          if (film == null) {
            if (discover == 'night' && item?.online != null) {
              _watch(const WatchRequest(WatchAction.cache, night: true));
            } else {
              _respond('请先选中探索里的影片', status: 'ambiguous');
            }
            return;
          }
          _executing = true;
          _silentExit = true;
          _mic?.stop();
          unawaited(
            desk.want(film, night: discover == 'night').then((_) {
              if (_currentOverlay) _finish(desk.saved(film) ? '已加入想看' : '这次没有保存成功', 1250);
            }),
          );
        } else {
          _executing = true;
          _silentExit = true;
          _mic?.stop();
          final member = widget.library.member;
          Navigator.of(context).maybePop().then((done) {
            if (done && desk.visible && desk.lib.member == member) {
              desk.browse?.call(mine: discover == 'mine', initial: discover);
            }
          });
        }
        return;
      }
      final action = watchRequest(text);
      if (action != null) {
        _handled = 'screen';
        _mic?.localResponse();
        _watch(action);
        return;
      }
      final transport =
          widget.overlay?.player != null
              ? text.replaceFirstMapped(RegExp(r'第([零一二三四五六七八九十百0-9]+)(?:个分集|分集|[pP])'), (m) => '第${m[1]}集')
              : text;
      final command = parseVoiceCommand(transport);
      if (command != null) {
        _handled = 'screen';
        _mic?.localResponse();
        unawaited(_command(command, snapshot));
        _mic?.outcome('screen', _screenStatus, 'control', _showing ? _hits.length : 0);
        return;
      }
    }
    if (_heard.isEmpty) return;
    if (RegExp(r'^(退出|结束对话|关闭语音|停止收音)$').hasMatch(_heard)) {
      _mic?.stop();
      return;
    }
    if (voiceResearch.pending && RegExp(r'^(取消|别查了|取消查询|取消任务)$').hasMatch(_heard)) {
      voiceResearch.cancel();
      _handled = 'cancel';
      return;
    }
    final request = spokenRequest(text);
    if (request != null) {
      _startSpokenQuery(request);
    } else if (title != null &&
        ((_warmTitle != null && exactSpokenTitle(_warmTitle!, title)) ||
            widget.library.search(title).any((w) => exactSpokenTitle(w, title)))) {
      _startSpokenQuery(SpokenRequest(title, play: false));
    }
    _warmTitle = null;
  }

  Work? _warmTitle;

  Future<Data> _voiceTool(String name, Data args) async {
    const denied = {'status': 'denied'};
    const ok = {'status': 'ok'};
    if (!_voiceActive || _heard.isEmpty) return denied;
    if (_handled == 'movie') {
      if (_queuedFilm != null && _filmRequest != null) {
        final base = _filmRequest!;
        final interpreted = movieRequest(base['query'] as String, hints: args);
        _submitFilm({...base, if (name == 'find_movie' && interpreted != null) ...interpreted, 'mode': base['mode']});
      }
      return {'status': _screenStatus, 'count': _suggestions.length};
    }
    if (_handled == 'search' || _handled == 'play') return {'status': _screenStatus, 'count': _hits.length};
    if (_handled == 'screen') return {'status': _screenStatus, if (_showing) 'count': _hits.length};
    if (name == 'screen' || (name == 'play' && widget.overlay != null)) {
      _mic?.localResponse();
      _mic?.outcome('screen', 'denied', 'rejected', 0);
      setState(() => _notice = '没听清要选哪部，请说片名或序号');
      return denied;
    }
    if (_handled.isNotEmpty) return {'status': 'ok', 'count': _hits.length};
    final turn = _utterance;
    bool active() => _voiceActive && turn == _utterance;
    final title = (args['title'] as String? ?? '').trim();
    if (name != 'play' && name != 'search') _handled = name;
    switch (name) {
      case 'search':
        if (!canLookUpTitle(title) || RegExp(r'^(不要|别搜|别找|取消|停止|退出)').hasMatch(_heard)) {
          _mic?.localResponse();
          _mic?.outcome('search', 'denied', 'rejected', 0);
          setState(() => _notice = '请再说一遍完整片名');
          return denied;
        }
        _startSpokenQuery(SpokenRequest(title, play: false));
        return {'status': _screenStatus, 'count': _hits.length};
      case 'history':
        _mic?.localResponse();
        _cancel();
        _showing = true;
        _answer = '';
        _heading = '最近观看';
        setState(() {
          _query = '';
          _confirmed = null;
          _waiting = false;
          _hits = widget.library.recent;
          _result = _hits.isEmpty ? null : 0;
          _notice =
              _hits.isEmpty
                  ? '暂无观看记录'
                  : widget.overlay == null
                  ? '最近观看'
                  : null;
        });
      case 'find_movie':
        final request = movieRequest(_rawSpeech, hints: args, previous: _filmRequest, visible: _suggestions);
        if (request == null) return denied;
        _findFilm(request, voice: true);
        _submitFilm(request);
        return {'status': 'pending'};
      case 'research':
        final question = args['question'];
        if (question is! String || !RegExp(r'查|更|版本|画质|高清|资料|清晰|帮我找|核实|确认|几集|上线|上映|首播|播出').hasMatch(_heard)) {
          return denied;
        }
        return voiceResearch.start(widget.library, question, active);
      case 'status':
        return voiceResearch.status(widget.library);
      case 'cancel':
        voiceResearch.cancel();
        return {'status': 'cancelled'};
      case 'play':
        if (!spokenPlayback(_rawSpeech)) return denied;
        final index = args['index'] as int, season = args['season'] as int, episode = args['episode'] as int;
        // Global named play was handled solely from the transcript. The
        // legacy embedded microphone accepts only a matching screen choice.
        final choice = parseVoiceCommand(_rawSpeech);
        if (choice == null ||
            choice.episode != episode ||
            choice.season != season ||
            (choice.index != 0 && choice.index != index)) {
          return denied;
        }
        if (index < 0 || season < 0 || episode < 0 || season > 99 || episode > 9999 || (season != 0 && episode == 0)) {
          return denied;
        }
        Work? item;
        if (index > 0) {
          item = _hits.elementAtOrNull(index - 1);
          if (item != null && title.isNotEmpty && !exactSpokenTitle(item, title)) return denied;
        } else if (title.isNotEmpty) {
          return denied;
        } else if (_result != null) {
          item = _hits.elementAtOrNull(_result!);
        } else if (RegExp('继续|接着|上次|续播').hasMatch(_heard)) {
          item = widget.library.recent.firstOrNull;
        }
        if (item == null || item.privatePath != null) {
          setState(() => _notice = '请确认要播放的作品');
          return {'status': 'ambiguous'};
        }
        final slot = episode == 0 ? null : voiceEpisode(item, season, episode);
        if (episode > 0 && slot == null) {
          setState(() => _notice = '未能唯一确认这一集，请手动选集');
          return {'status': 'ambiguous'};
        }
        final currentIndex = _hits.indexOf(item);
        if (currentIndex >= 0) setState(() => _result = currentIndex);
        unawaited(_choose(item, slot));
        return ok;
      default:
        return denied;
    }
    return {'status': _hits.isEmpty && _job != null ? 'pending' : 'ok', 'count': _hits.length};
  }

  void _activate(int row, int col) {
    if (_listening) {
      _mic?.stop();
      return;
    }
    setState(() {
      _row = row;
      _col = col;
      _result = null;
    });
    if (row == 0) {
      _clearAssist();
      unawaited(switch (col) {
        0 => _input(),
        1 => _voice(),
        2 => _phone(),
        _ => _toggleCloud(),
      });
    } else if (row == 7) {
      switch (col) {
        case 0:
          _erase();
        case 1:
          if (_canRevisit) {
            unawaited(_revisit());
          } else {
            _setQuery('');
          }
        case 2:
          _goToResults();
      }
    } else {
      _setQuery(_query + _characters[(row - 1) * _columns + col]);
    }
  }

  void _erase() {
    if (_query.isNotEmpty) _setQuery(_query.characters.skipLast(1).toString());
  }

  bool get _canRevisit =>
      !widget.videoOnly &&
      _private == null &&
      _query.isEmpty &&
      !_listening &&
      widget.overlay == null &&
      widget.library.recentQueries.isNotEmpty;

  Future<void> _revisit() async {
    final member = _profile;
    final epoch = _epoch;
    final items = widget.library.recentQueries;
    final result = await showDialog<int>(
      context: context,
      builder:
          (ctx) => SimpleDialog(
            title: const Text('最近搜索'),
            children: [
              for (final (i, text) in [...items, '清除搜索记录'].indexed)
                ListTile(
                  autofocus: i == 0,
                  title: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.pop(ctx, i),
                ),
            ],
          ),
    );
    if (!mounted || !_active || !_canRevisit || epoch != _epoch || member != widget.library.member || result == null) {
      return;
    }
    if (result == items.length) {
      setState(widget.library.clearQueries);
    } else {
      _setQuery(items[result], preview: true);
    }
  }

  void _goToResults() {
    if (widget.videoOnly && _allowed && _query.isNotEmpty) {
      _setQuery(_query, submit: true);
      return;
    }
    if (_looking) {
      if (_hits.isNotEmpty) setState(() => _result = 0);
      return;
    }
    if (_suggestions.isNotEmpty && _hits.isEmpty) {
      setState(_showChoices);
      return;
    }
    if (_allowed && !_listening && _confirmed == null) {
      final request = movieRequest(_query);
      if (request != null) {
        _findFilm(request);
        return;
      }
    }
    if (_private == null &&
        widget.overlay == null &&
        !_listening &&
        _confirmed == null &&
        (widget.onVideo == null || videoIntent(_query) == null)) {
      // Platform searches and account commands do not belong to the family movie history.
      widget.library.submittedText(_query);
    }
    _setQuery(_query, submit: true, hint: _confirmed);
  }

  Future<void> _select(Work item, {bool hold = false, bool play = false, int? episode}) async {
    _mic?.stop();
    if (_opening) return;
    final started = TvMotion.beginImage();
    if (_looking || _suggestions.isNotEmpty || _submitted) setState(_clearAssist);
    if (item.privatePath case final path?) {
      if (_private == null || widget.library.kids) return;
      final epoch = _epoch;
      await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => CloudPage(initialPath: path)));
      if (mounted && _epoch == epoch) {
        setState(() => _resetScope());
        unawaited(_checkCloud());
        _focus.requestFocus();
      }
      return;
    }
    final job = _job;
    if (item.online != null && job != null && job.page == 0) {
      _debounce?.cancel();
      unawaited(_fetch(job));
    }
    if (item.online != null) {
      final intent = _intent;
      _openingIntent = intent;
      bool current() =>
          mounted && _active && intent == _intent && _profile == widget.library.member && job?.closed != true;
      try {
        final selected = await widget.engine.select(widget.library, item, current, session: job);
        if (!mounted || !current() || selected == null || ModalRoute.isCurrentOf(context) != true) return;
        item = selected;
      } on Object {
        if (current()) setState(() => _notice = '未能保存影片，请检查存储空间。');
        return;
      } finally {
        if (_openingIntent == intent) _openingIntent = null;
      }
    }
    if (play && widget.onVoicePlay != null) {
      widget.onVoicePlay!(item, episode);
    } else if (hold) {
      widget.onHold?.call(item);
    } else {
      widget.onOpen(item);
      TvMotion.searchTiming(SearchTiming.open, started, trace: _searchTrace);
    }
  }

  void _open(int index) {
    setState(() => _result = index);
    // The route focus scope restores this node when details are dismissed.
    _focus.requestFocus();
    unawaited(_select(_hits[index]));
  }

  int _width(int row) => switch (row) {
    0 => _showCloud ? 4 : 3,
    7 => 3,
    _ => _columns,
  };

  void _move(int dx, int dy) {
    _intent++;
    _waiting = false;
    if (_videoShown &&
        (_result != null && dy > 0 && _result! ~/ 3 == (_hits.length - 1) ~/ 3 ||
            _result == null && (_row == 7 && dy > 0 || _hits.isEmpty && dx > 0 && _col == _width(_row) - 1))) {
      _videoFocus = 0;
      _result = null;
      _waiting = false;
      _cancelPress();
      return;
    }
    if (_result case final index?) {
      final target = index + dx + dy * _resultsAcross;
      if (dy > 0 && target >= _hits.length && (_job?.more ?? false)) {
        unawaited(_job!.next(_updateResults));
      }
      if (dx < 0 && index % _resultsAcross == 0) {
        _result = null;
      } else if (dx > 0 && index % _resultsAcross == _resultsAcross - 1) {
        return;
      } else if (target >= 0 && target < _hits.length) {
        _result = target;
      } else if (dy > 0 && index ~/ _resultsAcross < (_hits.length - 1) ~/ _resultsAcross) {
        _result = _hits.length - 1;
      }
      return;
    }
    if (dx > 0 && _col == _width(_row) - 1 && _hits.isNotEmpty) {
      _result = 0;
      return;
    }
    final row = (_row + dy).clamp(0, 7);
    if (row != _row && _width(_row) != _width(row)) {
      if (row == 0) {
        _col = _col <= 3 ? 0 : _col - 3;
      } else if (_row == 0) {
        _col = _col == 0 ? 0 : _col + 3;
      } else {
        _col = _col * _width(row) ~/ _width(_row);
      }
    }
    _row = row;
    _col = (_col + dx).clamp(0, _width(row) - 1);
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (!_active) return KeyEventResult.ignored;
    if (event.synthesized) {
      if (_pressed != null) _updateFocus(_cancelPress);
      return KeyEventResult.handled;
    }
    final key = event.logicalKey;
    if (_videoFocus != null && _videoShown) {
      final i = _videoFocus!;
      final count = math.min(3, _batch?.posts.length ?? 0);
      if (event is! KeyUpEvent) {
        if (key == LogicalKeyboardKey.arrowLeft && i == 0 ||
            key == LogicalKeyboardKey.escape ||
            key == LogicalKeyboardKey.goBack ||
            key == LogicalKeyboardKey.browserBack) {
          setState(() => _videoFocus = null);
        } else if (key == LogicalKeyboardKey.arrowUp) {
          setState(() {
            _videoFocus = null;
            _result = _hits.isEmpty ? null : 0;
          });
        } else if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowLeft) {
          setState(() => _videoFocus = (i + (key == LogicalKeyboardKey.arrowRight ? 1 : -1)).clamp(0, count + 1));
        } else if (_accept.contains(key) && event is KeyDownEvent) {
          if (i == count + 1) {
            _goYouTube();
          } else {
            _goVideo(i == count ? 0 : i + 1);
          }
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.voiceDial) {
      if (event is KeyDownEvent) unawaited(_voice());
      return KeyEventResult.handled;
    }
    if (_looking &&
        _findingFilm &&
        const [LogicalKeyboardKey.escape, LogicalKeyboardKey.goBack, LogicalKeyboardKey.browserBack].contains(key)) {
      if (event is KeyDownEvent) {
        setState(() {
          _clearAssist();
          _notice = '已取消';
        });
      }
      return KeyEventResult.handled;
    }
    if (_listening && !_choosingName) {
      if (event is KeyDownEvent) _mic?.stop();
      return KeyEventResult.handled;
    }
    if (_choosingName) {
      if (event is KeyUpEvent) return KeyEventResult.handled;
      if (_accept.contains(key)) {
        if (event is KeyDownEvent) _acceptHint(_suggestions[_hintIndex!]);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.goBack ||
          key == LogicalKeyboardKey.browserBack) {
        if (event is KeyDownEvent) _back();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
        setState(
          () =>
              _hintIndex = (_hintIndex! + (key == LogicalKeyboardKey.arrowUp ? -1 : 1)).clamp(
                0,
                _suggestions.length - 1,
              ),
        );
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) return KeyEventResult.handled;
    }
    if (_accept.contains(key)) {
      final index = _result;
      if (index == null && _row == 7 && _col == 2 && _canLookup) {
        if (event is KeyDownEvent && _pressed == null) {
          _updateFocus(() => _pressed = key);
        } else if (event is KeyUpEvent && _pressed == key) {
          _updateFocus(() => _pressed = null);
        } else {
          return KeyEventResult.handled;
        }
        _hold.handle(event, onTap: _goToResults, onHold: () => unawaited(_lookup()));
        return KeyEventResult.handled;
      }
      if (event is KeyDownEvent && _pressed == null) {
        _updateFocus(() => _pressed = key);
      } else if (event is KeyUpEvent && _pressed == key) {
        _updateFocus(() => _pressed = null);
        if (index == null) {
          _activate(_row, _col);
          return KeyEventResult.handled;
        }
        if (widget.onHold == null) {
          _open(index);
          return KeyEventResult.handled;
        }
      } else {
        return KeyEventResult.handled;
      }
      if (index != null && widget.onHold != null) {
        _hold.handle(
          event,
          onTap: () => _open(index),
          onHold: () {
            if (!mounted || !_active || _result == null) return;
            setState(_cancelPress);
            unawaited(_select(_hits[_result!], hold: true));
          },
        );
      }
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (_pressed != null) setState(_cancelPress);
    switch (key) {
      case LogicalKeyboardKey.contextMenu when _showCloud:
        if (event is KeyDownEvent) unawaited(_toggleCloud());
      case LogicalKeyboardKey.escape:
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.browserBack:
        if (event is KeyDownEvent) _back();
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowRight:
        if (_embedded && key == LogicalKeyboardKey.arrowLeft && _result == null && _col == 0) {
          if (event is KeyDownEvent) _leave();
        } else if (key == LogicalKeyboardKey.arrowUp && (_result == null ? _row == 0 : _result! < _resultsAcross)) {
          if (event is KeyDownEvent) _leave();
        } else {
          final dx =
              key == LogicalKeyboardKey.arrowRight
                  ? 1
                  : key == LogicalKeyboardKey.arrowLeft
                  ? -1
                  : 0;
          final dy =
              key == LogicalKeyboardKey.arrowDown
                  ? 1
                  : key == LogicalKeyboardKey.arrowUp
                  ? -1
                  : 0;
          _updateFocus(() => _move(dx, dy));
        }
      case LogicalKeyboardKey.backspace:
        _erase();
      case LogicalKeyboardKey.browserSearch:
        if (event is KeyDownEvent && _query.trim().isNotEmpty) _goToResults();
      default:
        final character = key.keyLabel.toUpperCase();
        if (character.length != 1 || !_characters.contains(character)) return KeyEventResult.ignored;
        _setQuery(_query + character);
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) =>
      widget.overlay != null
          ? _overlay()
          : VoiceSurface(
            capture:
                () => VoiceTarget(
                  allowed: _allowed && !_opening && !_choosingName,
                  work: _result == null ? null : _hits.elementAtOrNull(_result!),
                  items: List.unmodifiable(_hits),
                  video: (raw) {
                    if (widget.onVideo == null || !_allowed) return false;
                    _spokenVideo = videoIntent(raw, inVideo: widget.videoOnly);
                    return _spokenVideo != null;
                  },
                  onVoiceEnd: (restore) {
                    final intent = _spokenVideo;
                    _spokenVideo = null;
                    if (restore && intent != null && mounted && _allowed) widget.onVideo?.call(intent);
                  },
                  onVoice: _listening ? _detachVoice : null,
                ),
            child: PopScope(
              canPop:
                  !_listening && !_looking && !_choosingName && (_embedded || _result == null && _videoFocus == null),
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && _active) _back();
              },
              child: Focus(
                focusNode: _focus,
                autofocus: !_embedded,
                onFocusChange: (focused) {
                  if (!focused && mounted && _pressed != null) setState(_cancelPress);
                },
                onKeyEvent: _keys,
                child: Material(
                  type: MaterialType.transparency,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      RepaintBoundary(
                        child: RawImage(
                          image: _wash ??= _background(),
                          fit: BoxFit.fill,
                          filterQuality: FilterQuality.low,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(48, 60, 48, 24),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 286,
                              child: RepaintBoundary(
                                child: ValueListenableBuilder<int>(
                                  valueListenable: _keyboardChanges,
                                  builder: (_, _, _) => _keyboard(),
                                ),
                              ),
                            ),
                            const SizedBox(width: 44),
                            Expanded(child: RepaintBoundary(child: _results())),
                          ],
                        ),
                      ),
                      if (_mic case final mic?)
                        Positioned(left: 0, right: 0, bottom: 0, height: 168, child: VoiceStrip(voice: mic)),
                    ],
                  ),
                ),
              ),
            ),
          );

  Widget _keyboard() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(height: 35, child: Text(_private == null ? '搜索' : '搜索网盘', style: type(23, bold: true))),
      const SizedBox(height: 13),
      Row(
        children: [
          Expanded(
            child: _key(0, 0, _query.isEmpty ? '系统输入' : _query, icon: _query.isEmpty ? TvIcons.keyboard_rounded : null),
          ),
          const SizedBox(width: 8),
          SizedBox(width: 48, child: _key(0, 1, '', icon: TvIcons.mic_rounded, label: '语音搜索')),
          const SizedBox(width: 8),
          SizedBox(width: 48, child: _key(0, 2, '', icon: TvIcons.qr_code_rounded, label: '手机输入')),
          if (_showCloud) ...[
            const SizedBox(width: 8),
            SizedBox(
              width: 48,
              child: _key(
                0,
                3,
                '',
                icon: _private == null ? TvIcons.cloud_outlined : TvIcons.public_rounded,
                label: _private == null ? '仅搜索网盘' : '返回公开搜索',
              ),
            ),
          ],
        ],
      ),
      const SizedBox(height: 10),
      SizedBox(
        height: 18,
        child: Text(_keyboardHint, style: type(13, color: muted), maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      const SizedBox(height: 12),
      // A single fixed surface keeps the 36-key field light. The focus
      // moves independently, with neither per-key blur nor a second rim.
      TvGlass(
        key: const ValueKey('search-keyboard'),
        radius: 20,
        tint: const Color(0x251c2333),
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (int row = 1; row <= 6; row++) ...[if (row > 1) const SizedBox(height: 6), _letterRow(row)],
          ],
        ),
      ),
      const SizedBox(height: 12),
      Row(
        children: [
          Expanded(child: _key(7, 0, '退格', icon: TvIcons.backspace_outlined)),
          const SizedBox(width: 6),
          Expanded(child: _key(7, 1, _canRevisit ? '最近搜索' : '清空')),
          const SizedBox(width: 6),
          Expanded(child: _key(7, 2, _query.trim().isEmpty ? '结果' : '搜索', icon: TvIcons.search_rounded)),
        ],
      ),
    ],
  );

  Widget _letterRow(int row) {
    final focused = _active && !_choosingName && _result == null && _videoFocus == null && _row == row ? _col : -1;
    final pressed = focused >= 0 && _pressed != null;
    final motion = widget.library.motion && !MediaQuery.disableAnimationsOf(context);
    return _letterRows.putIfAbsent(
      (row, focused, pressed, motion),
      () => RepaintBoundary(
        child: Row(
          children: [
            for (int col = 0; col < _columns; col++) ...[
              if (col > 0) const SizedBox(width: 6),
              Expanded(child: _key(row, col, _characters[(row - 1) * _columns + col])),
            ],
          ],
        ),
      ),
    );
  }

  Widget _key(int row, int col, String text, {IconData? icon, String? label}) {
    final active = _active && !_choosingName && _result == null && _videoFocus == null && row == _row && col == _col;
    final pressed = active && _pressed != null;
    final color = active ? ink : Colors.white;
    const radius = 22.0;
    final button = Semantics(
      button: true,
      label: label,
      focused: active,
      child: GestureDetector(
        onTap: () => _activate(row, col),
        onLongPress: row == 7 && col == 2 && _canLookup ? () => unawaited(_lookup()) : null,
        child: Container(
          height:
              row == 0
                  ? 42
                  : row == 7
                  ? 38
                  : 33,
          padding: EdgeInsets.symmetric(horizontal: row == 0 && col == 0 ? 14 : 4),
          decoration:
              active
                  ? const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(radius)))
                  : row == 0 || row == 7
                  ? TvGlass.surface(radius: radius, tint: const Color(0x47778299))
                  : const BoxDecoration(color: Colors.transparent),
          child: Row(
            mainAxisAlignment: row == 0 && col == 0 ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              if (icon != null) Icon(icon, size: row == 0 ? 21 : 17, color: color),
              if (text.isNotEmpty) ...[
                if (icon != null) const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type(row == 7 ? 14 : 17, bold: active, color: color),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (row > 0 && row < 7) {
      // Match TvLift's reduced-motion, easing and press response. Draw
      // inactive letters directly onto the row; only moving keys transform.
      final motion = widget.library.motion && !MediaQuery.disableAnimationsOf(context);
      return TvTween(
        value: motion && active ? (pressed ? -.25 : 1) : 0,
        duration:
            !motion
                ? Duration.zero
                : pressed
                ? TvLift.press
                : active
                ? TvLift.enter
                : TvLift.leave,
        curve: TvLift.easing,
        child: button,
        builder: (_, t, child) => t == 0 ? child! : Transform.scale(scale: 1 + .056 * t, child: child),
      );
    }
    return TvLift(
      shadow: false,
      focused: active,
      pressed: pressed,
      motion: widget.library.motion,
      scale: row == 0 && col == 0 ? 1.025 : 1.056,
      radius: radius,
      rim: false,
      child: button,
    );
  }

  String get _keyboardHint {
    if (_looking) return _hits.isEmpty ? '' : '按返回取消 AI 查名';
    if (_choosingName) {
      return _order != null
          ? '上下选择 · 返回取消'
          : _findingFilm
          ? '上下选择 · 确定搜索'
          : '按返回保留原结果';
    }
    if (_suggestions.isNotEmpty) return 'AI 已找到片名，长按「搜索」查看';
    if (_aiNote != null || _notice != null) return _aiNote ?? _notice!;
    final top = _active && _result == null && _row == 0;
    if (top && _col == 1 && _allowed) return '长按菜单键说话，按返回结束';
    if (top && _col == 2) return '手机与电视连接同一网络后扫码';
    if (_private != null) return '按菜单返回公开搜索';
    if (top && _col == 3) return '仅搜索网盘';
    if (!_active || _result != null || _searching) return '';
    if (_canLookup) return '长按「搜索」让 AI 帮你查片名';
    if (_hits.isEmpty) return '';
    if (widget.library.kids) return '试试拼音首字母 DXT';
    if (_canSubmit && _query.isNotEmpty) return _job == null ? '按「搜索」联网查找' : '';
    if (_hasSites && !widget.library.networkSearch) return '联网搜索已关闭';
    return _query.isEmpty ? '输入片名或拼音首字母' : '';
  }

  String get _status {
    if (_hits.isEmpty) return '';
    if (_searching) return '正在搜索';
    return _job?.status ?? '';
  }

  String get _emptyHint {
    if (_private != null) return '只查本机网盘索引，搜索词不发往其他站点';
    if (widget.library.kids) return '试试中文片名、英文名或拼音首字母';
    if (_offlineSearch) return '请检查网络或稍后再试';
    if ((_job?.failed ?? 0) > 0) return '部分来源未响应';
    if (_job != null) return '试试完整片名，或用语音、扫码输入';
    if (!widget.library.networkSearch) return '可在设置中开启联网搜索';
    if (!_hasSites) return '可在「在线点播」中添加内容源';
    return '选择键盘下方的「搜索」联网查找';
  }

  Widget _resultHeading() {
    final selected = _active && _result != null ? _hits[_result!] : null;
    final heading =
        (selected != null && selected.displayTitle.characters.length > 11 ? selected.displayTitle : null) ??
        (_query.isNotEmpty
            ? _hits.length == 1
                ? '匹配影片'
                : '找到 ${_hits.length} 部'
            : _private != null
            ? '我的网盘'
            : widget.library.kids
            ? '少儿精选'
            : widget.library.recent.isNotEmpty
            ? '最近播放与精选'
            : '精选影视与音乐');
    final status = _looking ? (_hits.isEmpty ? '' : 'AI 查名中 · 约 1–2 分钟') : _status;
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(heading, maxLines: 1, style: type(21, bold: true)),
            ),
          ),
        ),
        if (status.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 182),
              child: Text(status, maxLines: 1, overflow: TextOverflow.ellipsis, style: type(13, color: muted)),
            ),
          ),
      ],
    );
  }

  Widget _results() {
    if (_hintIndex case final index?) {
      final order = _order;
      final missing =
          order != null && _suggestions[index].series && (order.request.season == 0 || order.request.episode == 0);
      return TitleChoices(
        items: _suggestions,
        selected: index,
        choose: _acceptHint,
        purpose:
            order == null
                ? null
                : missing
                ? (_listening ? '请说第几季、第几集' : '长按菜单键，说第几季、第几集')
                : _listening
                ? '说序号或按确定保存'
                : '上下选择，确定保存 · 长按菜单说序号',
      );
    }
    final first = math.max(0, ((_result ?? 0) ~/ _resultsAcross - (_videoShown ? 1 : 2)) * _resultsAcross);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_hits.isNotEmpty) SizedBox(height: 35, child: _resultHeading()),
        const SizedBox(height: 13),
        if (_looking && _hits.isEmpty)
          Expanded(
            child: Center(
              child: Semantics(
                liveRegion: true,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_filmWait.split(' · ').first, style: type(21, bold: true)),
                    const SizedBox(height: 9),
                    if (!_findingFilm) Text('约 1 到 2 分钟 · 按返回取消', style: type(15, color: muted)),
                  ],
                ),
              ),
            ),
          )
        else if (_hits.isEmpty)
          Expanded(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_searching && widget.library.motion && !MediaQuery.disableAnimationsOf(context)) ...[
                    const ExcludeSemantics(child: TvActivity()),
                    const SizedBox(height: 14),
                  ],
                  Text(
                    _private != null && _query.isEmpty
                        ? '输入网盘片名'
                        : _searching
                        ? '正在搜索'
                        : _offlineSearch
                        ? '联网搜索暂不可用'
                        : _job == null && _private == null && !widget.library.kids
                        ? '本机没有匹配的作品'
                        : '没有匹配的作品',
                    style: type(20, bold: true),
                  ),
                  if (!_searching) ...[
                    const SizedBox(height: 6),
                    Text(_emptyHint, style: type(14, color: muted), textAlign: TextAlign.center),
                  ],
                ],
              ),
            ),
          )
        else
          RowWindow(
            key: ValueKey(_query),
            first: first ~/ _resultsAcross,
            total: (_hits.length + _resultsAcross - 1) ~/ _resultsAcross,
            visible: _videoShown ? 2 : 3,
            stride: 126,
            spacing: 9,
            bleed: 7,
            motion: widget.library.motion,
            rowBuilder:
                (row) => Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = row * _resultsAcross; i < math.min((row + 1) * _resultsAcross, _hits.length); i++) ...[
                      if (i > row * _resultsAcross) const SizedBox(width: 15),
                      _hit(i),
                    ],
                  ],
                ),
          ),
        if (_videoShown) _videoSection(),
      ],
    );
  }

  // The nine image layers are stable during repeated remote presses.
  // A new immutable Work object automatically invalidates a stale thumbnail.
  final _faces = Expando<Widget>();

  Widget _face(Work item) {
    final noImage = !item.isMusic && item.landscape.isEmpty && item.posterArt.isEmpty;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          WideTileArt(item),
          if (noImage)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                child: Text(
                  item.displayTitle,
                  style: filmTitleStyle(item, 16),
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _hit(int i) {
    final item = _hits[i];
    final selected = _active && _result == i;
    final progress = widget.library.progress(item);
    final info = progress > 0 ? widget.library.resumeLabel(item) : tileInformation(item);
    final titleOnCard = !item.isMusic && item.landscape.isEmpty && item.posterArt.isEmpty;
    return Semantics(
      button: true,
      focused: selected,
      key: ValueKey('search-hit-${item.id}'),
      child: GestureDetector(
        onTap: () => widget.overlay == null ? _open(i) : _choose(item, null),
        child: SizedBox(
          width: 168,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TvLift(
                focused: selected,
                pressed: selected && _pressed != null,
                motion: widget.library.motion,
                child: CinemaHero(
                  item: item,
                  enabled: selected && widget.library.motion && !item.isMusic,
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8.5),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _faces[item] ??= _face(item),
                          if (selected && !titleOnCard && info.isNotEmpty && widget.overlay == null)
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: DecoratedBox(
                                decoration: const BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [Colors.transparent, Color(0xdf000000)],
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(9, 16, 9, 7),
                                  child: Text(
                                    info,
                                    style: type(TvType.caption),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ),
                          if (progress > 0) TileProgress(progress),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 5),
              Row(
                children: [
                  if (item.isMusic) ...[
                    const Icon(TvIcons.music_note_rounded, color: muted, size: 16),
                    const SizedBox(width: 3),
                  ],
                  Expanded(
                    child: Text(
                      titleOnCard ? tileInformation(item) : item.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type(14, bold: selected, color: selected ? Colors.white : muted).copyWith(height: 1.10),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
