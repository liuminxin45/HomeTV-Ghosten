import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'cinema_plan.dart';
import 'cinema_quality.dart';
import 'clip_player.dart';
import 'episode_inventory.dart';
import 'library.dart' show Work;
import 'playback_browser.dart';
import 'playback_health.dart';
import 'playback_preferences.dart';
import 'playback_stage.dart';
import 'playback_support.dart';
import 'quark_api.dart';
import 'quark_index.dart';
import 'short_drama.dart';
import 'trial.dart';
import 'vod_library.dart';
import 'vod_quality.dart';
import 'voice_command.dart';
import 'voice_player.dart';
import 'voice_surface.dart';
import 'work_identity.dart';

/// Original route indices, never the position in a sorted list, identify
/// playback records. URL leases live only as long as their episode.
Future<void> playCinema(
  BuildContext context, {
  required VodTitle title,
  required int episode,
  required int? route,
  required Future<QuarkStream> Function(VodRoute) resolve,
  required Future<void> Function(int episode, int route, Duration position, Duration total) record,
  required bool Function() active,
  bool Function()? canStart,
  bool autoplay = true,
  bool restart = false,
  Duration? resumeAt,
  String? member,
  PlaybackSupport? support,
  CinemaResolver? cancellableResolve,
  VodProbe Function() probe = VodHttpProbe.new,
}) async {
  if (!active() || episode < 0 || episode >= title.episodes.length) return;
  if (route != null && (route < 0 || route >= title.episodes[episode].routes.length)) return;
  final requested = Stopwatch()..start();
  final trace = Trial.trace();
  final quality = CinemaQuality(member ?? '');
  final preferences =
      member != null && member.isNotEmpty && title.series && title.id.isNotEmpty
          ? PlaybackPreferences(member, title.id)
          : null;
  if (member != null) await Future.wait([quality.load(), if (preferences != null) preferences.load()]);
  if (!context.mounted || !active() || !(canStart?.call() ?? true)) {
    Trial.event('player', 'startup_path', status: 'cancel', trace: trace, ms: requested.elapsedMilliseconds);
    return;
  }
  var pending = Future<void>.value();
  var failed = false;
  var saved = 0;
  await Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder:
          (_, _, _) => _CinemaPlayer(
            requested: requested,
            trace: trace,
            title: title,
            episode: episode,
            route: route,
            autoplay: autoplay,
            resumeAt: restart ? Duration.zero : resumeAt,
            quality: quality,
            preferences: preferences,
            support: support,
            persistent: member != null,
            probe: probe,
            resolve: cancellableResolve ?? (r, _) => resolve(r),
            active: active,
            save: (i, r, position, total, replacement) {
              pending = pending
                  .then((_) async {
                    if (!active()) return;
                    if (replacement == null) {
                      await record(i, r, position, total);
                    } else {
                      await support!.recordReplacement(
                        replacement.title,
                        replacement.episode,
                        replacement.route,
                        position,
                        total,
                      );
                    }
                    saved++;
                  })
                  .catchError((Object _) {
                    failed = true;
                  });
            },
          ),
    ),
  );
  await pending;
  if (member != null) await quality.flush();
  await preferences?.flush();
  if (saved > 0 || failed || (preferences?.failed ?? false)) {
    Trial.event(
      'player',
      'save',
      trace: trace,
      status: failed || (preferences?.failed ?? false) ? 'error' : 'ok',
      metrics: {'success': saved},
    );
  }
  if (failed && context.mounted && active()) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('进度未保存，请检查电视存储空间')));
  } else if ((preferences?.failed ?? false) && context.mounted && active()) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('本季播放偏好未保存，请检查电视存储空间')));
  }
}

typedef _Fresh = ({VodTitle title, int episode, int route});

class _CinemaPlayer extends StatefulWidget {
  const _CinemaPlayer({
    required this.requested,
    required this.trace,
    required this.title,
    required this.episode,
    required this.route,
    required this.autoplay,
    required this.resolve,
    required this.active,
    required this.save,
    required this.resumeAt,
    required this.quality,
    required this.preferences,
    required this.persistent,
    required this.support,
    required this.probe,
  });
  final Stopwatch requested;
  final String trace;
  final VodTitle title;
  final int episode;
  final int? route;
  final bool autoplay;
  final Duration? resumeAt;
  final CinemaQuality quality;
  final PlaybackPreferences? preferences;
  final bool persistent;
  final PlaybackSupport? support;
  final VodProbe Function() probe;
  final CinemaResolver resolve;
  final bool Function() active;
  final void Function(int, int, Duration, Duration, _Fresh?) save;
  @override
  State<_CinemaPlayer> createState() => _CinemaPlayerState();
}

class _CinemaPlayerState extends State<_CinemaPlayer> with WidgetsBindingObserver {
  final _sleep = PlaybackSleep();
  final _remote = CinemaRemote();
  final _coverKey = GlobalKey(debugLabel: 'playback stage');
  late final _art = Work.result(widget.title).backdrop;
  final _focus = FocusNode(debugLabel: 'cinema session');
  Completer<void>? _menuHold;
  final _sessionTime = Stopwatch()..start();
  final _attemptTime = Stopwatch();
  int _starts = 0, _errors = 0, _streams = 0;
  bool _pressureSwitch = false;
  int _failureFocus = 0;
  int _recoveryAttempts = 0;
  List<({String label, VoidCallback run})> get _recovery => [
    (label: _mismatch ? '从头播放' : '重试', run: _retry),
    if (_plan.item.routes.length > 1)
      (label: '换个版本', run: () => unawaited(_waitingMenu(versions: true)))
    else if (widget.support != null)
      (label: '稍后观看', run: _actions.last.select),
  ];
  late final Stopwatch _path = widget.requested;
  int _sourceType = 0, _selectMs = 0, _resolveMs = 0;
  int? _firstMs;
  int? _lookupMs;
  VodSample? _confirmedProbe;
  void _finishPath(String status, {bool rendered = false}) {
    if (!_path.isRunning) return;
    _path.stop();
    Trial.event(
      'player',
      'startup_path',
      trace: widget.trace,
      status: status,
      ms: _path.elapsedMilliseconds,
      metrics: {
        'code': _sourceType,
        'select_ms': _selectMs,
        'resolve_ms': _resolveMs,
        if (_startup != null) 'decode_ms': _startup!.inMilliseconds,
        if (_firstMs != null) 'first_ms': _firstMs!,
        'rendered': rendered ? 1 : 0,
        if (_lookupMs != null) 'lookup_ms': _lookupMs!,
        if (_confirmedProbe case final probe?) ...{'probe_ms': probe.mediaMs, 'byte_ms': probe.firstByteMs},
        'resumed': _startAt > Duration.zero ? 1 : 0,
        'automatic': _switching ? 1 : 0,
        if (widget.support is PlaybackSample) 'diagnostic': 1,
      },
    );
  }

  void _beginPath() {
    _finishPath('cancel');
    _path
      ..reset()
      ..start();
    _firstMs = null;
    _lookupMs = null;
    _confirmedProbe = null;
    _sourceType = 0;
    _selectMs = 0;
    _resolveMs = 0;
    _startup = null;
  }

  void _routeChange(int reason) {
    if (!_path.isRunning || const [25, 26, 27].contains(reason)) _beginPath();
    Trial.event(
      'player',
      'switch_route',
      trace: widget.trace,
      status: 'start',
      metrics: {'reason': reason, 'resumed': (_start ?? Duration.zero) > Duration.zero ? 1 : 0},
    );
  }

  final _cooldown = Stopwatch();
  bool _local = false, _switchRequested = false;
  final _badCopies = <int>{};
  final _tried = <String>{};
  _Fresh? _fresh;
  CinemaPlan? _candidate;
  String? _notice;
  Timer? _noticeTimeout;
  Completer<void>? _voiceHold;
  int get _slot => _plan.available ? _plan.index : _plan.item.route;
  bool get _canRecover => !_cooldown.isRunning || _cooldown.elapsed.inSeconds >= 15;

  late int _index = widget.episode;
  late Duration? _start = widget.resumeAt;
  late SeasonPlayback? _choices = widget.preferences?.forEpisode(widget.title.episodes[_index]);
  late bool _rememberLock = widget.route != null && !widget.title.episodes[_index].pinned;
  late CinemaPlan _plan = _make(_index, widget.route);
  CinemaPlan? _upcoming;
  Future<void>? _preparing;
  late final Timer _guard;
  QuarkStream? _stream;
  bool _failed = false, _paused = false, _foreground = true, _mismatch = false, _closing = false;
  int _attempt = 0;
  bool _switching = false;
  bool _cancelledNext = false;
  int? _preflightFor;
  final _budget = Stopwatch();
  final _reported = Stopwatch();
  bool _confirmed = false;
  Duration _startAt = Duration.zero;
  Duration? _expectedDuration, _startup;
  final _clock = Stopwatch();
  bool get _active => mounted && !_closing && widget.active();
  bool get _autoplay {
    if (_cancelledNext ||
        !widget.autoplay ||
        (!_plan.available && _fresh == null) ||
        !widget.title.canAdvance(_index)) {
      return false;
    }
    final next = widget.title.episodes[_index + 1];
    return episodeEdition(_plan.item, _slot) == episodeEdition(next, next.route);
  }

  int? _pin(int index) {
    final e = widget.title.episodes[index];
    return e.pinned && e.route >= 0 && e.route < e.routes.length ? e.route : null;
  }

  CinemaPlan _make(int index, int? lock, {bool preflight = false, int? preferred}) => CinemaPlan(
    widget.title.episodes[index],
    widget.quality,
    widget.resolve,
    trace: widget.trace,
    valid: () => _active,
    allowBackup: () => _uncovered && !_paused && !_closing,
    lock: lock,
    preferred: preferred,
    preferences: index != _index ? widget.preferences?.forEpisode(widget.title.episodes[index]) : _choices,
    probe: widget.probe,
    preflight: preflight,
    fromStart: index == _index && _start == Duration.zero,
  );

  @override
  void initState() {
    super.initState();
    _lookupMs = widget.requested.elapsedMilliseconds;
    WidgetsBinding.instance.addObserver(this);
    _sleep.addListener(_onSleep);
    QuarkIndex.changes.addListener(_discardNext);
    widget.support?.addListener(_supportChanged);
    _guard = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_upcoming?.stale ?? false) _discardNext();
      if (_failed || _switchRequested) _considerSwitch();
      if (_failed) _finishPath('error');
      if (!_active) {
        _plan.cancel();
        _discardNext();
        if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
      }
    });
    _budget.start();
    scheduleMicrotask(() => _prepare(_plan, _attempt, rank: true));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) ?? false) _restoreFocus();
  }

  void _restoreFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_uncovered && !_focus.hasFocus && _focus.canRequestFocus) _focus.requestFocus();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) _restoreFocus();
    if (!_foreground) {
      _discardNext();
      _cancelCandidate();
      if (_stream == null && !_failed) {
        _attempt++;
        _plan.cancel();
      }
    } else if (_stream == null && !_failed && !_plan.active && _active) {
      _restart(_make(_index, _plan.lock), rank: true);
    }
  }

  @override
  void dispose() {
    _finishPath(_failed ? 'error' : 'cancel');
    Trial.event(
      'player',
      'session',
      trace: widget.trace,
      ms: _sessionTime.elapsedMilliseconds,
      status:
          _failed
              ? 'error'
              : _starts == 0
              ? 'cancel'
              : 'ok',
      metrics: {'attempts': _streams, 'success': _starts, 'failures': _errors},
    );
    _closing = true;
    widget.support?.removeListener(_supportChanged);
    _noticeTimeout?.cancel();
    _cancelCandidate();
    _voiceHold?.complete();
    _voiceHold = null;
    _menuHold?.complete();
    _menuHold = null;
    _focus.dispose();
    _sleep.dispose();
    WidgetsBinding.instance.removeObserver(this);
    QuarkIndex.changes.removeListener(_discardNext);
    _guard.cancel();
    _plan.cancel();
    _discardNext();
    super.dispose();
  }

  void _showNotice(String message) {
    if (!_active) return;
    _noticeTimeout?.cancel();
    setState(() => _notice = message);
    _noticeTimeout = Timer(const Duration(seconds: 5), () {
      if (_active) setState(() => _notice = null);
    });
  }

  void _supportChanged() {
    if (!_active) return;
    _switchRequested |= widget.support!.takeSwitch(_index);
    setState(() {});
    _considerSwitch();
  }

  _Fresh? _verified() {
    final option = widget.support?.replacement(_index);
    if (option == null || option.episode < 0 || option.episode >= option.title.episodes.length) return null;
    final original = widget.title;
    final other = option.title;
    if (original.series != other.series ||
        original.year.isNotEmpty && other.year.isNotEmpty && original.year != other.year ||
        workEdition(original.name) != workEdition(other.name)) {
      return null;
    }
    final aliases = [original.name, ...original.aliases].map(cleanWorkTitle).toSet()..remove('');
    if (![other.name, ...other.aliases].map(cleanWorkTitle).any(aliases.contains)) return null;
    final item = other.episodes[option.episode];
    if (option.route < 0 ||
        option.route >= item.routes.length ||
        episodeEdition(item, option.route) != episodeEdition(_plan.item, _slot)) {
      return null;
    }
    if (original.series) {
      final number = EpisodeInventory.numberOf(_plan.item.name);
      if (number == null || number != EpisodeInventory.numberOf(item.name)) return null;
    }
    final candidate = item.routes[option.route];
    if (_tried.contains(candidate.url) || widget.quality.incompatible(_plan.item, candidate)) return null;
    return option;
  }

  bool get _uncovered =>
      _active && _foreground && _voiceHold == null && _menuHold == null && (ModalRoute.of(context)?.isCurrent ?? false);

  void _cancelCandidate() {
    _candidate?.cancel();
    _candidate = null;
  }

  // A copy can finish after the original route selection. Check only
  // matching slots. A failed online route may still have a valid LAN copy.
  QuarkStream? _cached(int slot) => _badCopies.contains(slot) ? null : widget.support?.cached(_index, slot);

  bool get _copyReady {
    if (_local || widget.support == null) return false;
    final item = _plan.item;
    for (var slot = 0; slot < item.routes.length; slot++) {
      if (_plan.lock != null && slot != _plan.lock) continue;
      if (episodeEdition(item, slot) != episodeEdition(item, _slot)) continue;
      if (_cached(slot) != null && !widget.quality.incompatible(item, item.routes[slot])) return true;
    }
    return false;
  }

  void _considerSwitch() {
    if (widget.support == null || !_uncovered || _paused || _candidate != null) return;
    if (!_switchRequested && (!_failed || _plan.lock != null || _mismatch)) return;
    if (_copyReady) {
      final local = _make(_index, _plan.lock);
      if (local.selectCache(_cached) != null) {
        _switchRequested = false;
        _discardNext();
        _switching = true;
        _budget
          ..reset()
          ..start();
        _routeChange(20);
        _restart(local);
        return;
      }
      local.cancel();
    }
    if (_fresh != null) return;
    final option = _verified();
    if (option == null) return;
    _switchRequested = false;
    unawaited(_resolveFresh(option));
  }

  // Preserve the current decoder during authorization. Recheck the target
  // afterwards, since switching accounts, seeking or leaving can invalidate it.
  Future<void> _resolveFresh(_Fresh option) async {
    final item = option.title.episodes[option.episode];
    final url = item.routes[option.route].url;
    final probe =
        _candidate = CinemaPlan(
          item,
          widget.quality,
          widget.resolve,
          trace: widget.trace,
          valid: () => _active,
          lock: option.route,
          fromStart: true,
        );
    final original = _plan;
    try {
      await probe.prepare();
      final stream = await probe.open();
      if (!_active || _candidate != probe || original != _plan || !probe.active) return;
      if (!_uncovered || _paused) {
        _switchRequested = true;
        return;
      }
      final current = _verified();
      if (current == null || current.title.episodes[current.episode].routes[current.route].url != url) return;
      _tried.add(url);
      if (stream == null) {
        Trial.event('player', 'failure', trace: widget.trace, status: 'error', metrics: {'reason': 9, 'fresh': 1});
        _errors++;
        _showNotice('暂时无法切换播放版本');
        return;
      }
      _discardNext();
      _switching = true;
      _budget
        ..reset()
        ..start();
      _routeChange(21);
      _restart(original, replacement: option, prepared: stream);
    } finally {
      probe.cancel();
      if (_candidate == probe) _candidate = null;
    }
  }

  List<({String label, VoidCallback select})> get _actions {
    final support = widget.support;
    if (support == null) return const [];
    final index = _index;
    final ticket = _attempt;
    bool valid() => _active && _index == index && _attempt == ticket;
    Future<void> request(bool cache) async {
      if (!valid()) return;
      try {
        final text = await (cache ? support.cache(index) : support.rescue(index));
        if (valid() && text.isNotEmpty) _showNotice(text);
      } catch (_) {
        if (valid()) _showNotice('暂时无法连接，请稍后再试');
      }
    }

    return [
      if (_copyReady || _fresh == null && _verified() != null)
        (
          label: '切到准备好的版本',
          select: () {
            if (!valid()) return;
            _switchRequested = true;
            _considerSwitch();
          },
        ),
      (label: '寻找更流畅的版本', select: () => unawaited(request(false))),
      (label: '稍后观看', select: () => unawaited(request(true))),
    ];
  }

  Future<void> _waitingMenu({required bool versions}) async {
    if (!_uncovered) return;
    final hold = _menuHold = Completer<void>();
    final ticket = _attempt;
    try {
      if (versions) {
        await _pick(_paused);
        return;
      }
      final actions = _actions;
      if (actions.isEmpty) return;
      final choice = await showPlaybackMenu(
        context,
        title: '播放选项',
        initial: 0,
        rows: [for (final action in actions) (label: action.label, current: false)],
      );
      if (choice != null && _active && _foreground && ticket == _attempt) actions[choice].select();
    } finally {
      if (_menuHold == hold) {
        if (mounted && _failureFocus != 0) setState(() => _failureFocus = 0);
        _menuHold = null;
        hold.complete();
        _restoreFocus();
        if (_switchRequested && ticket == _attempt) _considerSwitch();
      }
    }
  }

  VoiceTarget _waitingVoice() {
    if (!_uncovered || _stream != null) return const VoiceTarget(allowed: false);
    final ticket = _attempt;
    return VoiceTarget(
      work: Work.result(widget.title),
      title: widget.title.name,
      episodeIndex: _index,
      progress: _failed ? '暂时无法播放' : '正在准备播放',
      player: _WaitingVoice(this, ticket),
    );
  }

  void _onSleep() {
    _paused = true;
    _discardNext();
  }

  void _discardNext() {
    _plan.cancelChecks();
    _upcoming?.cancel();
    _upcoming = null;
    _preparing = null;
    _preflightFor = null;
  }

  late final _short = isShortDrama(widget.title);
  int _safeAheadFor = -1;

  void _prefetch(Duration position, Duration total) {
    if (!_foreground || _paused || !_autoplay || total.inSeconds < (_short ? 20 : 60)) return;
    if (_short && (_safeAheadFor != _index || position.inSeconds < 3)) return;
    final tail = widget.title.endingSeconds;
    final remaining = (total - position).inSeconds - (total.inSeconds > tail * 2 ? tail : 0);
    final window = _short ? (total.inSeconds ~/ 3).clamp(8, 45) : (total.inSeconds ~/ 5).clamp(12, 45);
    if (remaining > window + 8) {
      if (_upcoming != null) _discardNext();
      return;
    }
    if (remaining > window || remaining <= 1 || _preflightFor == _index) return;
    _preflightFor = _index;
    final next = _upcoming = _make(_index + 1, _pin(_index + 1), preflight: true);
    _preparing = next.prepare().catchError((Object _) {
      // A preflight has no authority to mark a valid episode unavailable.
      next.cancel();
    });
  }

  Future<void> _prepare(
    CinemaPlan plan,
    int attempt, {
    bool rank = false,
    Future<void>? warming,
    QuarkStream? prepared,
  }) async {
    bool valid() =>
        _active && _foreground && _attempt == attempt && plan == _plan && (ModalRoute.of(context)?.isActive ?? false);
    if (!valid()) return;
    final preparing = Stopwatch()..start();
    _attemptTime
      ..reset()
      ..start();
    final support = widget.support;
    QuarkStream? cache() => support == null || _fresh != null ? null : plan.selectCache(_cached);
    QuarkStream? local;
    final warm =
        support != null && (rank || warming != null)
            ? Future<void>.sync(support.warm).timeout(const Duration(milliseconds: 350)).catchError((Object _) {})
            : null;
    if (warming != null) await warming;
    if (!valid()) return;
    if (rank) {
      local = cache();
      if (local == null) await plan.prepare();
    }
    if (local == null && warm != null) await warm;
    if (!valid()) return;
    if (!plan.active || warming != null && plan.stale) {
      _restart(_make(_index, plan.lock), rank: true);
      return;
    }
    _selectMs += preparing.elapsedMilliseconds;
    while (valid() && (plan.available || prepared != null)) {
      local ??= cache();
      final beforeOpen = preparing.elapsedMilliseconds;
      final source = prepared ?? local ?? await plan.open();
      if (!valid()) return;
      _resolveMs += preparing.elapsedMilliseconds - beforeOpen;
      if (prepared == null && local == null && plan.changedOnOpen) {
        _switching = true;
        _routeChange(28);
      }
      // A pending lease may complete under the version menu. Do not attach
      // that decoder until dismissal. A selection invalidates the old ticket.
      while (valid()) {
        final hold = _voiceHold ?? _menuHold;
        if (hold == null) break;
        await hold.future;
      }
      if (!valid()) return;
      if (source != null) {
        _local = local != null;
        _streams++;
        _pressureSwitch = false;
        final replacement = _fresh;
        final selected =
            replacement == null
                ? plan.current
                : replacement.title.episodes[replacement.episode].routes[replacement.route];
        final code =
            _local
                ? 1
                : source.rendition == 'original'
                ? 2
                : source.rendition != null
                ? 3
                : privateRoute(selected)
                ? 4
                : 5;
        _sourceType = code;
        _confirmedProbe = local == null && replacement == null ? plan.confirmedProbe : null;
        Trial.event(
          'player',
          'ready_route',
          trace: widget.trace,
          ms: _path.elapsedMilliseconds,
          metrics: {'code': code, 'ready': plan.hotBackup ? 1 : 0, 'automatic': _switching ? 1 : 0},
        );
        Trial.event(
          'player',
          'prepare',
          trace: widget.trace,
          ms: preparing.elapsedMilliseconds,
          metrics: {'local': _local ? 1 : 0, 'fresh': _fresh != null ? 1 : 0, 'code': code},
        );
        if (_local || _fresh != null) _switchRequested = false;
        _startup = null;
        _firstMs = null;
        _clock
          ..reset()
          ..start();
        _reported.stop();
        _startAt = _start ?? widget.title.startFor(_index);
        _expectedDuration =
            _startAt > Duration.zero && (_start != null || plan.item.resume > Duration.zero) && plan.item.duration > 0
                ? Duration(milliseconds: plan.item.duration)
                : null;
        setState(() {
          _stream = source;
          _failed = false;
          _confirmed = false;
        });
        return;
      }
      _errors++;
      Trial.event('player', 'failure', trace: widget.trace, status: 'error', metrics: {'reason': 9});
      if (!plan.advance() || _budget.elapsed.inSeconds >= 25) break;
      _routeChange(9);
      _switching = true;
    }
    if (valid()) {
      Trial.event(
        'player',
        'prepare',
        trace: widget.trace,
        status: 'error',
        ms: preparing.elapsedMilliseconds,
        metrics: {'reason': plan.incompatible ? 6 : 10},
      );
      if (_rollback(plan)) return;
      setState(() {
        _mismatch |= plan.incompatible;
        _failed = true;
      });
      _finishPath('error');
    }
  }

  void _restart(
    CinemaPlan plan, {
    bool rank = false,
    Future<void>? warming,
    bool exhausted = false,
    _Fresh? replacement,
    QuarkStream? prepared,
  }) {
    if (!_active) return;
    _cancelCandidate();
    _fresh = replacement;
    _local = false;
    _failureFocus = 0;
    final ticket = ++_attempt;
    if (plan != _plan) _plan.cancel();
    setState(() {
      _stream = null;
      _plan = plan;
      _confirmed = false;
      _failed = exhausted;
    });
    _restoreFocus();
    if (exhausted) {
      _finishPath('error');
      return;
    }
    // Native playback has a single channel handler. Always unmount the old
    // instance before installing the replacement, including fast retries.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_active && ticket == _attempt) {
        unawaited(_prepare(plan, ticket, rank: rank, warming: warming, prepared: prepared));
      }
    });
  }

  // The pending source is held at the same boundary as a version choice.
  // A late lease cannot start a discarded episode behind the picker.
  Future<void> _browseWaiting() async {
    if (!_uncovered || widget.title.episodes.length < 2) return;
    final hold = _menuHold = Completer<void>();
    final ticket = _attempt;
    final current = _index;
    bool valid() => _active && _foreground && ticket == _attempt && _index == current;
    _budget.stop();
    try {
      final choice = await showPlaybackBrowser(context, PlaybackList.series(widget.title, current), valid: valid);
      if (choice != null && valid() && choice.index != current) {
        _change(choice.index - current, waiting: true);
      }
    } finally {
      if (_menuHold == hold) {
        if (mounted && _failureFocus != 0) setState(() => _failureFocus = 0);
        _menuHold = null;
        hold.complete();
        if (mounted) {
          if (ticket == _attempt) _budget.start();
          _restoreFocus();
        }
      }
    }
  }

  void _change(int delta, {bool waiting = false}) {
    final target = _index + delta;
    if (!_active ||
        !_foreground ||
        (!waiting && _stream == null) ||
        target < 0 ||
        target >= widget.title.episodes.length) {
      return;
    }
    final warm =
        delta == 1 &&
        _upcoming != null &&
        _upcoming!.active &&
        !_upcoming!.stale &&
        _upcoming!.lock == _pin(target) &&
        identical(_upcoming!.item, widget.title.episodes[target]);
    final next = warm ? _upcoming! : _make(target, _pin(target));
    final task = warm ? _preparing : null;
    if (warm) _upcoming = null;
    _discardNext();
    _beginPath();
    _index = target;
    _recoveryAttempts = 0;
    _tried.clear();
    _badCopies.clear();
    _notice = null;
    _noticeTimeout?.cancel();
    _switchRequested = false;
    _cooldown.stop();
    _choices = next.preferences;
    _rememberLock = false;
    _cancelledNext = false;
    _paused = false;
    _start = null;
    _mismatch = false;
    _switching = false;
    _budget
      ..reset()
      ..start();
    _restart(next, rank: !warm, warming: task);
  }

  bool _rollback(CinemaPlan plan) {
    if (!plan.restoreReserve()) return false;
    _budget
      ..reset()
      ..start();
    _switching = true;
    _routeChange(24);
    _restart(plan);
    return true;
  }

  bool _fail(ClipProblem? issue) {
    final reason = _pressureSwitch ? 7 : issue?.trialReason ?? 6;
    _errors++;
    Trial.event(
      'player',
      'failure',
      trace: widget.trace,
      status: reason == 1 ? 'timeout' : 'error',
      ms: _clock.elapsedMilliseconds,
      metrics: {'reason': reason, 'local': _local ? 1 : 0, 'fresh': _fresh != null ? 1 : 0},
    );
    _discardNext();
    if (_confirmed) {
      _beginPath();
      _budget
        ..reset()
        ..start();
    }
    if (_local) {
      // Retry the online source of this same slot: a LAN outage says
      // nothing about the original CDN, binding, or edition.
      _badCopies.add(_slot);
      _routeChange(22);
      _switching = true;
      _restart(_plan);
      return true;
    }
    if (_fresh case final fresh?) {
      final source = fresh.title.episodes[fresh.episode].routes[fresh.route];
      if (issue == null) {
        widget.quality.differentCut(_plan.item, source);
      } else {
        widget.quality.failure(
          source,
          stalled: issue == ClipProblem.timeout,
          unsupported: issue == ClipProblem.unsupported,
        );
      }
      _switching = true;
      if (_plan.available) _routeChange(23);
      _restart(_plan, exhausted: !_plan.available);
      return true;
    }
    if (issue == null) _mismatch = true;
    if (issue == ClipProblem.seekFailed) _mismatch = false;
    final more = _plan.advance(
      incompatible: issue == null,
      refresh: issue == ClipProblem.denied || issue == ClipProblem.unavailable,
      transient: issue?.transient ?? false,
      unsupported: issue == ClipProblem.unsupported,
      stalled: issue == ClipProblem.timeout,
    );
    _switching = true;
    final exhausted = !more || _budget.elapsed.inSeconds >= 25 || ++_recoveryAttempts > 2;
    if (exhausted && _rollback(_plan)) return true;
    if (!exhausted) _routeChange(reason);
    _restart(_plan, exhausted: exhausted);
    return true;
  }

  void _voiceRoute(int target, bool paused) {
    if (!_active || !_foreground || !_confirmed || !_plan.available) return;
    _discardNext();
    _rememberLock = false;
    _paused = paused;
    _switching = true;
    _budget
      ..reset()
      ..start();
    _routeChange(25);
    _restart(_make(_index, null, preferred: target), rank: true);
  }

  Future<bool> _pick(bool paused) async {
    final plan = _plan;
    final ticket = _attempt;
    // The first menu row is automatic. Use original route indexes for
    // playback and historical progress, including when the menu scrolls.
    final choice = await showPlaybackMenu(
      context,
      title: '播放版本',
      initial: (plan.lock ?? -1) + 1,
      rows: [
        (label: '自动', current: plan.lock == null),
        for (final (i, route) in plan.item.routes.indexed)
          (label: widget.quality.label(route, i), current: plan.lock == i),
      ],
    );
    if (choice == null || !_active || !_foreground || plan != _plan || ticket != _attempt) return false;
    _discardNext();
    _switchRequested = false;
    _mismatch = false;
    _paused = paused;
    _switching = true;
    _budget
      ..reset()
      ..start();
    _recoveryAttempts = 0;
    _rememberLock = choice != 0;
    if (choice == 0) _choices?.selectVersion(null, null);
    _routeChange(26);
    _restart(_make(_index, choice == 0 ? null : choice - 1), rank: true);
    return true;
  }

  void _retry() {
    _recoveryAttempts = 0;
    final lock = _plan.lock;
    if (_mismatch) _start = Duration.zero;
    _switching = false;
    _mismatch = false;
    _budget
      ..reset()
      ..start();
    _routeChange(27);
    _restart(_make(_index, lock), rank: true);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (!_uncovered) return KeyEventResult.ignored;
    if (_stream != null && _remote.attached) return _remote.handle(node, event);
    final key = event.logicalKey;
    final multiple = _plan.item.routes.length > 1;
    final down = event is KeyDownEvent;
    if (_failed && (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight)) {
      if (down) setState(() => _failureFocus = key == LogicalKeyboardKey.arrowLeft ? 0 : _recovery.length - 1);
      return KeyEventResult.handled;
    }
    switch (key) {
      case LogicalKeyboardKey.escape:
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.browserBack:
      case LogicalKeyboardKey.gameButtonB:
        if (down) Navigator.of(context).pop();
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.gameButtonA:
      case LogicalKeyboardKey.space:
      case LogicalKeyboardKey.mediaPlayPause:
        if (down && _failed) _recovery[_failureFocus].run();
      case LogicalKeyboardKey.arrowDown when widget.title.episodes.length > 1:
        if (down) unawaited(_browseWaiting());
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.contextMenu:
      case LogicalKeyboardKey.arrowDown:
        if (down && (multiple || widget.support != null)) {
          unawaited(
            _waitingMenu(versions: multiple && (key == LogicalKeyboardKey.arrowRight || widget.support == null)),
          );
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // The native player's channel must detach between attempts. Keep the focus
  // and voice owner above that boundary so the remote never follows the old view.
  @override
  Widget build(BuildContext context) => VoiceSurface(
    capture: () => _stream == null ? _waitingVoice() : _remote.capture(),
    child: Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _key,
      onFocusChange: _remote.focusChanged,
      child: _body(),
    ),
  );

  Widget _body() {
    final plan = _plan;
    final item = plan.item;
    final stream = _stream;
    final multiple = item.routes.length > 1;
    final notice = _notice ?? widget.support?.notice(_index);
    final panel = PlaybackStage(
      key: _coverKey,
      title: widget.title.name,
      episode: widget.title.series ? item.name : '',
      art: _art,
      switching: _switching,
      elapsed: _path.elapsed,
      failure:
          !_failed
              ? null
              : _mismatch
              ? '版本进度不一致'
              : plan.failure ?? '暂时无法播放',
      actions: _failed ? _recovery : const [],
      selected: _failureFocus,
      notice: _notice ?? (_failed ? notice : null),
    );
    if (stream == null) return panel;
    final i = _index, r = _slot;
    final title = widget.title;
    final advance = _autoplay;
    final fresh = _fresh;
    final local = _local;
    final route = fresh == null ? plan.current : fresh.title.episodes[fresh.episode].routes[fresh.route];
    bool current() => _active && identical(stream, _stream) && _plan == plan && _index == i;
    void remember(Duration pos, Duration total, {bool persist = false}) {
      if (!current() || total <= Duration.zero || pos.isNegative) return;
      _start = pos;
      title.last = i;
      item
        ..route = r
        ..position = pos.inMilliseconds
        ..duration = total.inMilliseconds;
      if (persist) {
        _reported
          ..reset()
          ..start();
        widget.save(i, r, pos, total, fresh);
      }
    }

    return ClipPlayer(
      remote: _remote,
      preparing: panel,
      trial: (trace: widget.trace, local: local, fresh: fresh != null),
      cinema: VoiceCinema(title, i, r, widget.quality, (target, paused) {
        if (current()) _voiceRoute(target, paused);
      }, manual: plan.lock != null),
      sleep: _sleep,
      asset: stream.url,
      followRoute: !local && widget.persistent && privateRoute(route) ? route.url : null,
      notice: notice,
      actions: _actions,
      onFlow: (observed, blocked) {
        Trial.event(
          'player',
          'flow',
          trace: widget.trace,
          status: blocked > 0 ? 'warn' : 'ok',
          metrics: {
            'observed_ms': observed * 1000,
            if (widget.support is PlaybackSample) 'diagnostic': 1,
            'stall_ms': blocked * 1000,
            'code':
                local
                    ? 1
                    : stream.rendition == 'original'
                    ? 2
                    : stream.rendition != null
                    ? 3
                    : privateRoute(route)
                    ? 4
                    : 5,
          },
        );
        if (!local && widget.persistent) {
          widget.quality.flow(route, observed, blocked);
          final support = widget.support;
          if (current() && _confirmed && plan.lock == null && widget.quality.needsReserve(route)) {
            if (support case final ReserveSupport reserve) reserve.considerReserve(i, r);
          }
          unawaited(widget.quality.flush());
        }
      },
      onHealth: (position, total, ahead, starving, pressure) {
        if (!current()) return false;
        widget.support?.progress(i, r, position, total, ahead, starving, local: local);
        if (_short) {
          final recovered =
              !starving && (local || ahead.inSeconds >= 6 || (total > position && position + ahead >= total));
          _safeAheadFor = recovered ? i : -1;
          if (!recovered && _upcoming != null) _discardNext();
        }
        if (pressure == PlaybackPressure.preflight) {
          _discardNext();
          if (fresh == null && !local) unawaited(plan.checkBackups());
        }
        if (pressure != PlaybackPressure.unstable || !_confirmed) return false;
        if (_canRecover && (local || fresh != null && plan.available || plan.lock == null && plan.hasBackup)) {
          _pressureSwitch = true;
          if (!local && fresh == null) plan.reserveCurrent();
          _cooldown
            ..reset()
            ..start();
          return true;
        }
        if (!local) widget.quality.failure(route, stalled: true);
        if (widget.support != null) _showNotice('可按菜单键选择其他版本');
        return false;
      },
      headers: stream.headers,
      subtitleUrl: privateRoute(route) ? null : item.subtitle,
      title: title.series ? '${title.name}  ·  ${item.name}' : title.name,
      start: _startAt,
      expectedDuration: _expectedDuration,
      skipEnding: advance ? Duration(seconds: title.endingSeconds) : Duration.zero,
      nextTitle: advance ? title.episodes[i + 1].name : null,
      synopsis: title.description,
      initiallyPaused: _paused,
      preferences: _choices,
      onPreferencesChanged: () {
        if (current()) _discardNext();
      },
      sessionActive: current,
      onCancelNext: () {
        if (!current()) return;
        _cancelledNext = true;
        _discardNext();
      },
      routeLabel:
          fresh != null
              ? '新版本'
              : multiple
              ? '${widget.quality.label(route, r)}  ${plan.lock == null ? '自动' : '已锁定'}'
              : null,
      onPlaying: (elapsed) {
        if (current()) {
          _startup = elapsed;
          _firstMs = (_path.elapsedMilliseconds - _clock.elapsedMilliseconds + elapsed.inMilliseconds).clamp(
            0,
            _path.elapsedMilliseconds,
          );
          if (widget.support case final PlaybackSample probe) {
            probe.started(local, elapsed, _startAt);
          }
        }
      },
      onPaused: (paused) {
        if (!current()) return;
        _paused = paused;
        if (paused) _discardNext();
        if (!paused && _switchRequested) scheduleMicrotask(_considerSwitch);
      },
      onSlowStart: () {
        if (current() && !_paused && _foreground && !local && fresh == null && !plan.hotBackup && plan.hasBackup) {
          unawaited(plan.checkBackups());
        }
      },
      hotBackup: () => current() && !local && fresh == null && plan.hotBackup && _canRecover,
      stallTimeout: Duration(seconds: plan.hasBackup ? 5 : 15),
      // A complete LAN copy has a same-edition original. Only shorten the
      // watchdog once the timeline has advanced, never during initial buffering.
      verifiedStallTimeout:
          local
              ? const Duration(seconds: 5)
              : plan.hasBackup
              ? const Duration(seconds: 4)
              : null,
      onVerified: () {
        // Only a visible native frame followed by 500 ms of continuous advance
        // counts. Position echoes and synthetic controllers are insufficient.
        if (current() && _firstMs != null) _finishPath('ok', rendered: true);
      },
      onCheckpoint: (position, total) {
        if (!current()) return;
        if (!_confirmed) {
          _confirmed = true;
          _recoveryAttempts = 0;
          _starts++;
          if (_startAt > Duration.zero) {
            Trial.event(
              'player',
              'resume',
              trace: widget.trace,
              ms: _attemptTime.elapsedMilliseconds,
              metrics: {'local': local ? 1 : 0, 'fresh': fresh != null ? 1 : 0, 'resumed': _switching ? 1 : 0},
            );
          }
          _mismatch = false;
          if (fresh == null && _rememberLock && plan.lock == r) {
            _choices?.selectVersion(route, CinemaQuality.fingerprint(route));
            _rememberLock = false;
          }
          if (!local) {
            final setup = fresh == null ? plan.setup : Duration.zero;
            widget.quality.success(route, setup + (_startup ?? _clock.elapsed), total: multiple ? total : null);
          }
          if (widget.persistent) unawaited(widget.quality.flush());
        }
        remember(position, total, persist: _reported.isRunning && _reported.elapsed.inSeconds >= 30);
        _prefetch(position, total);
      },
      onProgress: (position, total) => remember(position, total, persist: true),
      onIncompatible: () => current() && _fail(null),
      onFailure: (problem) => current() && _fail(problem),
      onRetry: _retry,
      onRoute: multiple ? _pick : null,
      playbackList: title.episodes.length > 1 ? () => PlaybackList.series(title, i) : null,
      onChannel: title.episodes.length > 1 ? _change : null,
      onEnded:
          advance
              ? () {
                if (current() && !_paused && _autoplay) _change(1);
              }
              : null,
    );
  }
}

/// A voice command may arrive before the decoder exists. Hold the prepared
/// source until the overlay releases ownership, including a very fast cache hit.
final class _WaitingVoice implements VoicePlayer {
  _WaitingVoice(this.owner, this.ticket);
  final _CinemaPlayerState owner;
  final int ticket;
  Completer<void>? _hold;

  @override
  Future<void> suspend() async {
    if (!owner._active ||
        !owner._foreground ||
        owner._stream != null ||
        owner._attempt != ticket ||
        owner._voiceHold != null ||
        _hold != null) {
      throw StateError('播放状态已变，请重试');
    }
    owner._voiceHold = _hold = Completer<void>();
  }

  @override
  Future<String> execute(VoiceCommand command) async => '当前尚未开始播放';

  @override
  void release({required bool restore}) {
    final hold = _hold;
    if (hold == null || owner._voiceHold != hold) return;
    owner._voiceHold = null;
    if (!restore && owner._attempt == ticket) owner._paused = true;
    hold.complete();
    if (restore) owner._considerSwitch();
  }
}
