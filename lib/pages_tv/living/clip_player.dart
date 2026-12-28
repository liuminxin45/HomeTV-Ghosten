import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/player.dart';
import 'album.dart';
import 'art.dart';
import 'follow_playback.dart';
import 'hold.dart';
import 'library.dart' show Work;
import 'media_stream.dart';
import 'motion.dart';
import 'playback_browser.dart';
import 'playback_health.dart';
import 'playback_preferences.dart';
import 'playback_stage.dart';
import 'trial.dart';
import 'tv_icons.dart';
import 'voice_command.dart';
import 'voice_player.dart';
import 'voice_surface.dart';

part 'playback_timeline.dart';
part 'playback_voice.dart';

/// Native errors can include a full URL, headers or a server response body.
/// Only these fixed messages may reach the screen.
enum ClipProblem {
  timeout('加载超时', true),
  unavailable('播放地址已失效', false),
  denied('来源拒绝播放', false),
  unsupported('格式或解码不支持', false),
  interrupted('播放中断', true),
  seekFailed('无法恢复播放位置', true);

  const ClipProblem(this.message, this.transient);
  final String message;
  final bool transient;

  // Stable diagnostics codes. Do not use index, native message or URI.
  int get trialReason => switch (this) {
    ClipProblem.timeout => 1,
    ClipProblem.unavailable => 2,
    ClipProblem.denied => 3,
    ClipProblem.unsupported => 4,
    ClipProblem.interrupted => 5,
    ClipProblem.seekFailed => 8,
  };

  static ClipProblem fromNative(String? detail) {
    final message = detail?.trim().toLowerCase() ?? '';
    if (message.startsWith('401') || message.startsWith('403')) return denied;
    if (message.startsWith('404') || message.startsWith('410')) return unavailable;
    if (message.contains('timeout') || message.contains('timed out')) return timeout;
    if (message.contains('decoder') || message.contains('unsupported') || message.contains('unrecognized')) {
      return unsupported;
    }
    return interrupted;
  }
}

/// The dialog owns the D-pad focus scope. Keep the focused row independent
/// of the currently playing version, speed or audio track.
Future<int?> showPlaybackMenu(
  BuildContext context, {
  required String title,
  required List<({String label, bool current})> rows,
  required int initial,
  Offset? anchor,
}) => showDialog<int>(
  context: context,
  barrierColor: const Color(0x59000000),
  builder:
      (ctx) => Dialog(
        alignment: anchor == null ? Alignment.centerRight : Alignment.topLeft,
        insetPadding:
            anchor == null
                ? const EdgeInsets.symmetric(horizontal: 48, vertical: 34)
                : EdgeInsets.fromLTRB(anchor.dx, anchor.dy, 24, 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: Color(0x23ffffff), width: .7),
        ),
        elevation: 0,
        backgroundColor: Colors.transparent,
        child: Focus(
          canRequestFocus: false,
          onKeyEvent: (_, event) {
            final key = event.logicalKey;
            if (key != LogicalKeyboardKey.goBack &&
                key != LogicalKeyboardKey.browserBack &&
                key != LogicalKeyboardKey.gameButtonB &&
                key != LogicalKeyboardKey.escape) {
              return KeyEventResult.ignored;
            }
            if (event is KeyDownEvent && (ModalRoute.of(ctx)?.isCurrent ?? false)) Navigator.pop(ctx);
            return KeyEventResult.handled;
          },
          child: Material(
            type: MaterialType.transparency,
            child: TvGlass(
              tint: const Color(0xee17191e),
              child: SizedBox(
                width: anchor == null ? 312 : 280,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(26, 22, 24, 8),
                      child: Text(title, style: type(21, bold: true)),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(14, 6, 14, 15),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final (index, row) in rows.indexed)
                              _PlaybackChoice(
                                row.label,
                                current: row.current,
                                autoFocus: index == initial,
                                choose: () => Navigator.pop(ctx, index),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
);

class _PlaybackChoice extends StatefulWidget {
  const _PlaybackChoice(this.label, {required this.current, required this.autoFocus, required this.choose});
  final String label;
  final bool current, autoFocus;
  final VoidCallback choose;
  @override
  State<_PlaybackChoice> createState() => _PlaybackChoiceState();
}

class _PlaybackChoiceState extends State<_PlaybackChoice> {
  final _states = WidgetStatesController();
  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    selected: widget.current,
    child: ValueListenableBuilder<Set<WidgetState>>(
      valueListenable: _states,
      builder:
          (_, states, child) => TvLift(
            focused: states.contains(WidgetState.focused),
            pressed: states.contains(WidgetState.pressed),
            scale: 1.026,
            radius: 22,
            rim: false,
            child: child!,
          ),
      child: TextButton(
        statesController: _states,
        autofocus: widget.autoFocus,
        onPressed: widget.choose,
        style: ButtonStyle(
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 15)),
          minimumSize: const WidgetStatePropertyAll(Size.fromHeight(40)),
          shape: const WidgetStatePropertyAll(StadiumBorder()),
          textStyle: WidgetStatePropertyAll(type(15)),
          foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.focused) ? ink : Colors.white),
          backgroundColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.focused) ? Colors.white : Colors.transparent,
          ),
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          splashFactory: NoSplash.splashFactory,
          animationDuration: Duration.zero,
        ),
        child: Row(
          children: [
            Expanded(child: Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis)),
            if (widget.current) ...[const SizedBox(width: 7), const Icon(TvIcons.check_rounded, size: 18)],
          ],
        ),
      ),
    ),
  );
}

/// The cinema page keeps one focus node for the whole session. Only the
/// decoder delegate changes while a failed native view is being torn down.
final class CinemaRemote {
  _ClipPlayerState? _owner;
  bool get attached => _owner != null;
  KeyEventResult handle(FocusNode node, KeyEvent event) => _owner?._onKey(node, event) ?? KeyEventResult.ignored;
  VoiceTarget capture() => _owner?._captureVoice() ?? const VoiceTarget(allowed: false);
  void focusChanged(bool focused) => _owner?._focusChanged(focused);
}

/// One playback session. Push on an opaque, zero-transition route.
class ClipPlayer extends StatefulWidget {
  const ClipPlayer({
    super.key,
    required this.asset,
    required this.title,
    required this.start,
    required this.onProgress,
    this.isLive = false,
    this.videoParts = false,
    this.videoWindow,
    this.videoSplit = false,
    this.onVideoKey,
    this.isAudio = false,
    this.privatePlayback = false,
    this.audioMotion = true,
    this.audioSubtitle,
    this.headers = const {},
    this.onEnded,
    this.nextTitle,
    this.synopsis,
    this.onCancelNext,
    this.onChannel,
    this.playbackList,
    this.lyrics,
    this.subtitleUrl,
    this.skipEnding = Duration.zero,
    this.onFailure,
    this.onRetry,
    this.onRoute,
    this.routeLabel,
    this.loadingHint,
    this.onPlaying,
    this.expectedDuration,
    this.onIncompatible,
    this.onCheckpoint,
    this.onFlow,
    this.onHealth,
    this.trial,
    this.notice,
    this.actions = const [],
    this.followRoute,
    this.onPaused,
    this.preferences,
    this.onPreferencesChanged,
    this.sessionActive,
    this.cinema,
    this.remote,
    this.preparing,
    this.sleep,
    this.stallTimeout = const Duration(seconds: 16),
    this.verifiedStallTimeout,
    this.onSlowStart,
    this.onVerified,
    this.hotBackup,
    this.initiallyPaused = false,
  });

  final String asset;
  final String title;
  final Duration start;
  final void Function(Duration position, Duration total) onProgress;
  final bool isLive;
  final bool videoParts;
  final Rect? videoWindow;
  final bool videoSplit;
  final KeyEventResult Function(KeyEvent event, VoidCallback checkpoint, bool failed)? onVideoKey;
  final ({String trace, bool local, bool fresh})? trial;
  final bool isAudio;

  /// Direct, potentially anonymous file browsing must never enable the mic.
  final bool privatePlayback;
  final bool audioMotion;
  final String? audioSubtitle;
  final Map<String, String> headers;
  final VoidCallback? onEnded;
  final String? nextTitle, synopsis;
  final VoidCallback? onCancelNext;
  final ValueChanged<int>? onChannel;
  final PlaybackList Function()? playbackList;
  final String? lyrics;
  final String? subtitleUrl;
  final Duration skipEnding;
  final bool Function(ClipProblem problem)? onFailure;
  final VoidCallback? onRetry;
  final Future<bool> Function(bool paused)? onRoute;
  final String? routeLabel;
  final String? loadingHint;
  final ValueChanged<Duration>? onPlaying;
  final String? followRoute;

  /// Duration recorded by the verified version, if this is a handoff.
  final Duration? expectedDuration;

  /// True means the owner will select a different version or show a prompt.
  final bool Function()? onIncompatible;

  /// In-memory events only. [onProgress] remains the persistence boundary.
  final void Function(Duration position, Duration total)? onCheckpoint;

  /// Return true only for a verified same-edition automatic handoff.
  final void Function(int observed, int blocked)? onFlow;
  final bool Function(Duration position, Duration total, Duration ahead, bool starving, PlaybackPressure pressure)?
  onHealth;
  final String? notice;
  final List<({String label, VoidCallback select})> actions;
  final ValueChanged<bool>? onPaused;
  final SeasonPlayback? preferences;
  final VoidCallback? onPreferencesChanged;
  final bool Function()? sessionActive;
  final VoiceCinema? cinema;
  final CinemaRemote? remote;
  final Widget? preparing;
  final PlaybackSleep? sleep;
  final Duration stallTimeout;
  final Duration? verifiedStallTimeout;
  final VoidCallback? onSlowStart;
  final VoidCallback? onVerified;
  final bool Function()? hotBackup;
  final bool initiallyPaused;

  @override
  State<ClipPlayer> createState() => _ClipPlayerState();
}

class _ClipPlayerState extends State<ClipPlayer> with WidgetsBindingObserver {
  final _player = PlayerController<String>();
  late final _sleep = widget.sleep ?? PlaybackSleep();
  _ClipVoice? _voice;
  final _leases = <MediaStreamLease>[];
  late final _lines = timedLyrics(widget.lyrics ?? '');
  late final _times = _lines.keys.toList()..sort();
  late final _lyricLine = ValueNotifier<int>(-1);
  late final _washSecond = ValueNotifier<int>(0);
  late final _progress = PlayerProgressController(_player);
  Timer? _hideTimer;
  Timer? _loadTimer, _slowStart;
  bool _visible = true;
  bool _finished = false;
  bool _leaving = false;
  late bool _manuallyPaused = widget.initiallyPaused;
  int _seekRevision = 0;
  bool _pausing = false;
  bool _playAfterPause = false;
  bool _choosing = false;
  bool _browsing = false;
  bool _timelineFocused = false;
  bool _endedWhileBrowsing = false;
  double _speed = 1;
  final _preview = ValueNotifier<Duration?>(null);
  LogicalKeyboardKey? _scanKey;
  Uri? _previewSource;
  Timer? _scanTimer, _previewTimer;
  bool _dragging = false;
  int? _nextIn;
  bool _stopNext = false;
  bool get _scanning => _scanKey != null || _dragging;
  bool get _nextVisible =>
      !_browsing &&
      _active &&
      !_audio &&
      !_stopNext &&
      _nextIn != null &&
      !_finished &&
      _playing &&
      !_choosing &&
      _preview.value == null &&
      !_manuallyPaused &&
      !_background;
  Duration? _pendingSeek;
  (Duration, Duration)? _lastReported;
  (Duration, Duration)? _lastGood;
  int _idleSeconds = 0;
  final _health = PlaybackHealth();
  int _stallSamples = 0;
  int _flowTicks = 0, _blockedTicks = 0;
  void _flushFlow() {
    if (_flowTicks == 0) return;
    widget.onFlow?.call(_flowTicks, _blockedTicks);
    _flowTicks = _blockedTicks = 0;
  }

  void _flushStall() {
    if (_stallSamples == 0) return;
    final ms = _stallSamples * 1000;
    _stallSamples = 0;
    Trial.event(
      'player',
      'buffer',
      trace: widget.trial?.trace,
      status: 'warn',
      ms: ms,
      metrics: {'stall_ms': ms, 'stalls': 1},
    );
  }

  bool _background = false;
  Stopwatch? _startup;
  Duration? _readyTime;
  bool _sourceSent = false;
  FollowPlayback? _evidence;
  Duration _beforeArm = Duration.zero;
  final _videoHold = RemoteHold();
  final _okHeld = ValueNotifier(false);
  final _appliedTracks = <String>{};
  bool _incompatible = false;
  Duration? _seekTarget;
  bool _corrected = false;
  int _offTarget = 0;
  bool get _guarded => widget.expectedDuration != null || widget.onIncompatible != null || widget.onCheckpoint != null;
  bool get _restoring => (widget.expectedDuration ?? Duration.zero) > Duration.zero && widget.start > Duration.zero;
  bool get _observing => !_background && !_choosing && !_pausing && !_manuallyPaused;
  bool get _ownsPlayback => _active && (widget.sessionActive?.call() ?? true);
  bool get _canPlay => _ownsPlayback && _observing && _voice == null;
  ClipProblem? _deferred;
  ClipProblem? _problem;

  bool get _failed => _problem != null;
  bool get _active => mounted && !_leaving && !_failed;
  bool get _audio => widget.isAudio || widget.asset.toLowerCase().endsWith('.m4a');
  bool get _playing => _player.status.value == PlayerStatus.playing;
  bool get _loading => _player.status.value == PlayerStatus.idle || _player.status.value == PlayerStatus.buffering;
  bool get _preparing =>
      widget.preparing != null &&
      !_audio &&
      (!_playing || _guarded) &&
      !_manuallyPaused &&
      !_finished &&
      _lastGood == null &&
      _voice == null;
  Duration get _timeout => Duration(seconds: widget.asset.startsWith('assets/') ? 12 : 32);

  bool _sameClip(ClipPlayer captured) =>
      _active &&
      !widget.privatePlayback &&
      !captured.privatePlayback &&
      !_background &&
      !_choosing &&
      !_finished &&
      _sourceSent &&
      widget.asset == captured.asset &&
      widget.title == captured.title &&
      widget.cinema?.episode == captured.cinema?.episode &&
      widget.cinema?.route == captured.cinema?.route &&
      identical(widget.cinema?.title, captured.cinema?.title) &&
      (captured.sessionActive?.call() ?? true);

  VoiceTarget _captureVoice() {
    final cinema = widget.cinema;
    if (!_sameClip(widget)) return const VoiceTarget(allowed: false);
    // Defense in depth for future standalone authenticated sources.
    if (widget.videoParts &&
        (!isBiliCdn(Uri.parse(widget.asset)) ||
            widget.headers.keys.any((k) => !const {'Referer', 'User-Agent'}.contains(k)))) {
      return const VoiceTarget(allowed: false);
    }
    if (!widget.videoParts &&
        cinema == null &&
        widget.headers.isNotEmpty &&
        Uri.tryParse(widget.asset)?.host != 'upload.wikimedia.org') {
      return const VoiceTarget(allowed: false);
    }
    final total = _player.duration.value;
    final episode = cinema != null && cinema.title.series ? cinema.current.name : null;
    return VoiceTarget(
      player: _ClipVoice(this, widget),
      work: cinema == null ? null : Work.result(cinema.title),
      title: widget.title,
      episodeIndex: cinema?.episode,
      synopsis: (widget.synopsis?.trim().isNotEmpty ?? false) ? widget.synopsis : null,
      progress:
          widget.isLive
              ? '正在直播'
              : total <= Duration.zero
              ? episode
              : [
                if (episode != null) episode,
                '${_playTime(_player.position.value)} / ${_playTime(total)}',
              ].join('  ·  '),
    );
  }

  void _sleepExpired() {
    if (!_active || !(widget.sessionActive?.call() ?? true)) return;
    _voice?._stop();
    _manuallyPaused = true;
    _resetScan();
    widget.onPaused?.call(true);
    _reportProgress();
    if (_sourceSent) unawaited(_pause(force: true));
    _showControls();
  }

  @override
  void initState() {
    super.initState();
    widget.remote?._owner = this;
    _sleep.addListener(_sleepExpired);
    WidgetsBinding.instance.addObserver(this);
    _player.status.addListener(_statusChanged);
    _player.fatalError.addListener(_checkError);
    _player.position.addListener(_checkEnding);
    if (widget.preferences != null) _player.trackGroup.addListener(_restoreTracks);
    if (_guarded) _player.duration.addListener(_validateDuration);
    if (_audio) _player.position.addListener(_syncAudio);
    if (widget.onFailure != null || _guarded) {
      // A buffering/ready loop can keep resetting a status-based timer.
      // Count only active seconds without forward playback instead.
      if (widget.onSlowStart != null) {
        _slowStart = Timer(const Duration(milliseconds: 1500), () {
          if (_canPlay && !_browsing && !_scanning && _lastGood == null) widget.onSlowStart?.call();
        });
      }
      _loadTimer = Timer.periodic(const Duration(seconds: 1), _watchPlayback);
    } else {
      _loadTimer = Timer(_timeout, _fail);
    }
  }

  @override
  void dispose() {
    _videoHold.cancel();
    if (widget.remote?._owner == this) widget.remote?._owner = null;
    _slowStart?.cancel();
    _flushFlow();
    _flushStall();
    _leaving = true;
    _voice = null;
    _sleep.removeListener(_sleepExpired);
    if (widget.sleep == null) _sleep.dispose();
    _evidence?.close();
    _okHeld.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _loadTimer?.cancel();
    _player.fatalError.removeListener(_checkError);
    _player.position.removeListener(_checkEnding);
    _player.trackGroup.removeListener(_restoreTracks);
    _player.duration.removeListener(_validateDuration);
    if (_audio) {
      _player.position.removeListener(_syncAudio);
      _lyricLine.dispose();
      _washSecond.dispose();
    }
    _player.status.removeListener(_statusChanged);
    _scanTimer?.cancel();
    _previewTimer?.cancel();
    _preview.dispose();
    _progress.dispose();
    for (final lease in _leases) {
      unawaited(lease.close());
    }
    unawaited(_player.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_active) return;
    _background = state != AppLifecycleState.resumed;
    if (_background) {
      _timelineFocused = false;
      // Inactive alone can be Android's permission prompt. Keep playback
      // paused and the lease inert until resumed; actual background revokes it.
      if (state != AppLifecycleState.inactive) _voice?.release(restore: false);
      _okHeld.value = false;
      _resetScan();
    }
    _idleSeconds = 0;
    if (state == AppLifecycleState.paused) {
      _reportProgress();
    } else if (!_background) {
      _resumeChecks();
      if (_manuallyPaused || _choosing) {
        unawaited(_pause());
        if (_manuallyPaused && !_visible && _voice == null) _showControls();
      }
    }
  }

  Future<Uri> _source(String value) async {
    if (value.startsWith('assets/')) return Uri(scheme: 'asset', host: '', path: '/flutter_assets/$value');
    final uri = Uri.parse(value);
    if (!const ['http', 'https'].contains(uri.scheme) || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      throw const FormatException('Unsupported media');
    }
    if (widget.headers.isEmpty) return uri;
    if (uri.origin != Uri.parse(widget.asset).origin) throw const FormatException('Unexpected origin');
    final lease = await MediaStreamLease.open(uri, widget.headers);
    if (!_active) {
      await lease.close();
      throw const FormatException('Cancelled');
    }
    _leases.add(lease);
    return lease.local;
  }

  bool _initialized = false;
  @override
  void didUpdateWidget(ClipPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_initialized && _active && widget.videoWindow != null && widget.videoSplit != oldWidget.videoSplit) {
      unawaited(
        _resize().catchError((Object _) {
          if (_active) _fail();
        }),
      );
    }
  }

  Future<void> _resize() => widget.videoSplit ? _player.exitFullscreen() : _player.enterFullscreen();

  Future<void> _start() async {
    if (!_active) return;
    if (widget.onPlaying != null && !_manuallyPaused) _startup = Stopwatch()..start();
    try {
      // The native view is measured during the route transition. Reset its
      // bounds so a slide or scale transition cannot leave the video offset.
      _initialized = true;
      await _resize();
      if (!_active) return;
      final media = await _source(widget.asset);
      final path = media.path.toLowerCase();
      if (!_audio && !widget.isLive && !path.endsWith('.m3u8') && !path.endsWith('.mpd') && !path.endsWith('.ts')) {
        _previewSource = media;
      }
      final caption = widget.subtitleUrl == null ? null : await _source(widget.subtitleUrl!);
      if (!_active) return;
      // Media3 starts with playWhenReady=true. A paused handoff must remain
      // silent even before the first Flutter status callback arrives.
      if (!_ownsPlayback) return;
      if (!_canPlay) await _player.pause();
      if (!_ownsPlayback) return;
      _sourceSent = true;
      await _player.setSource(
        PlaylistItem(
          url: media,
          subtitles:
              caption == null
                  ? null
                  : [
                    Subtitle(
                      url: caption,
                      mimeType:
                          caption.path.toLowerCase().endsWith('.vtt') ? SubtitleMimeType.vtt : SubtitleMimeType.srt,
                      language: 'zh',
                      label: '中文字幕',
                      selected: true,
                    ),
                  ],
          title: widget.title,
          start: widget.start.isNegative ? Duration.zero : widget.start,
        ),
      );
      if (_active && Platform.isAndroid && _guarded && !_audio) {
        _beforeArm = _startup?.elapsed ?? Duration.zero;
        _evidence = FollowPlayback.forSession(widget.followRoute);
        await _evidence?.arm();
      }
      if (_canPlay) {
        await _player.play();
      } else if (_active && !_pausing) {
        await _pause(force: true);
      }
    } on Exception catch (e) {
      _fail(ClipProblem.fromNative(e.toString()));
    }
  }

  void _checkError() {
    if (_guarded && !_sourceSent) return;
    final message = _player.fatalError.value;
    if (message != null) _fail(ClipProblem.fromNative(message));
  }

  void _watchPlayback(Timer timer) {
    if (!_active ||
        _finished ||
        _scanning ||
        _browsing ||
        _background ||
        _choosing ||
        (_guarded ? !_observing : _manuallyPaused && !_loading) ||
        (_lastGood != null && _player.status.value == PlayerStatus.paused)) {
      _idleSeconds = 0;
      _flushStall();
      _health.sample(timer.tick, observing: false, stalled: false);
      return;
    }
    if (widget.onHealth case final observe?) {
      final confirmed = _lastGood;
      final position = confirmed?.$1 ?? widget.start;
      final total = confirmed?.$2 ?? widget.expectedDuration ?? Duration.zero;
      final buffered = _player.bufferedPosition.value - position;
      final ahead = buffered.isNegative ? Duration.zero : buffered;
      // Native progress events arrive at 1 Hz. A single missing event is
      // ordinary jitter. A buffering event is direct evidence of starvation.
      final tracking = confirmed != null && _seekTarget == null && _voice == null;
      final stalled = _loading || (_idleSeconds >= 2 && ahead < const Duration(seconds: 2));
      if (widget.trial != null && tracking && stalled) {
        _stallSamples++;
      } else {
        _flushStall();
      }
      if (tracking && widget.onFlow != null) {
        _flowTicks++;
        if (stalled) _blockedTicks++;
        if (_flowTicks >= 30) _flushFlow();
      }
      final pressure = _health.sample(
        timer.tick,
        observing: tracking,
        stalled: stalled,
        aheadMs:
            total - position > const Duration(seconds: 15) && ahead < total - position ? ahead.inMilliseconds : null,
      );
      if (observe(position, total, ahead, !tracking || stalled, pressure)) {
        _fail(ClipProblem.timeout);
        return;
      }
    }
    final limit =
        _lastGood == null || _seekTarget != null
            ? widget.stallTimeout
            : widget.verifiedStallTimeout ?? widget.stallTimeout;
    final ready = _seekTarget == null && _loading && (widget.hotBackup?.call() ?? false);
    final cutoff = ready ? (_lastGood == null ? 3 : 2) : limit.inSeconds;
    if (++_idleSeconds >= cutoff) _fail(ClipProblem.timeout);
  }

  void _fail([ClipProblem problem = ClipProblem.interrupted]) {
    if (!_active) return;
    if (_browsing || _choosing || _background || _voice != null || (_guarded && _manuallyPaused && _sourceSent)) {
      _deferred ??= problem;
      return;
    }
    _slowStart?.cancel();
    _loadTimer?.cancel();
    _hideTimer?.cancel();
    _resetScan();
    _flushStall();
    _flushFlow();
    if (widget.cinema == null && widget.trial != null) {
      Trial.event(
        'live',
        'failure',
        trace: widget.trial?.trace,
        status: problem == ClipProblem.timeout ? 'timeout' : 'error',
        metrics: {'reason': problem.trialReason},
      );
    }
    _problem = problem;
    // Failed loads often report a valid duration and a bogus position of 0.
    // Don't replace the previous source's resume point with those values.
    if (_lastGood != null) _reportProgress();
    if (widget.onFailure?.call(problem) ?? false) {
      _leaving = true;
      return;
    }
    setState(() {});
  }

  void _statusChanged() {
    if (!_active || (_guarded && !_sourceSent)) return;
    if (_player.status.value == PlayerStatus.error) {
      _fail();
      return;
    }
    if (widget.onFailure == null && !_guarded) {
      _loadTimer?.cancel();
      if (_loading) _loadTimer = Timer(_timeout, _fail);
    }
    // Media3 can issue a late resume while a menu is covering the player.
    // Pause it before deferring validation until the route is visible again.
    if (_background || _choosing || _voice != null || !_ownsPlayback) {
      if (_playing) unawaited(_pause());
      return;
    }
    if (_guarded && !_loading && !_validateDuration()) return;
    if (_player.status.value == PlayerStatus.ended) {
      if (_voice != null || _manuallyPaused) return;
      if (_guarded) {
        if (!_observing || _finished) return;
        // An invalid resume can immediately end a shorter alternate.
        if (_lastGood == null || (_seekTarget != null && _seekTarget != _player.duration.value)) return;
      }
      _finish();
    } else if (_playing) {
      final startup = _startup;
      _startup = null;
      if (startup != null && !_choosing && !_manuallyPaused && !_background) {
        if (_guarded) {
          _readyTime = startup.elapsed;
        } else {
          widget.onPlaying?.call(startup.elapsed);
        }
      }
      // Android's PlayerViewPlugin calls play() on every Activity resume.
      // Its playing event may arrive after Flutter's resumed notification.
      if (_manuallyPaused || _choosing) {
        unawaited(_pause());
        return;
      }
      _finished = false;
    }
    _showControls();
  }

  void _resumeChecks() {
    _restoreTracks();
    if (!_active || _choosing || _background || (_guarded && _manuallyPaused)) return;
    if (_deferred case final problem?) {
      _deferred = null;
      _fail(problem);
    } else if (_guarded) {
      _validateDuration();
    }
  }

  // Allow minor container rounding and playlist boundaries, never transfer
  // across a substantially different cut (1% with a 2–10 second tolerance).
  bool _validateDuration() {
    if (!_active || !_sourceSent || _background || _choosing) return false;
    // A late duration event must not cause a route change during a pause.
    // _resumeChecks validates the latest duration before play resumes.
    if (_manuallyPaused) return true;
    final expected = widget.expectedDuration ?? Duration.zero;
    final total = _player.duration.value;
    if (expected <= Duration.zero || total <= Duration.zero) return true;
    final allowed = (expected.inMilliseconds ~/ 100).clamp(2000, 10000);
    if ((expected - total).abs().inMilliseconds <= allowed && (!_restoring || widget.start < total)) return true;
    _rejectTimeline();
    return false;
  }

  void _rejectTimeline() {
    if (!_active) return;
    _incompatible = true;
    _problem = ClipProblem.unsupported;
    _slowStart?.cancel();
    _loadTimer?.cancel();
    _hideTimer?.cancel();
    // The parent may leave its version dialog up while this view is attached.
    // Remove the native view and never forward this failure to the network retry.
    if (widget.onIncompatible?.call() ?? false) _leaving = true;
    if (mounted) setState(() {});
  }

  // Media3 sends the requested position on a seek and later reports actual
  // playback at one-second intervals. The echo alone does not prove playback.
  bool _checkpoint() {
    if (!_sourceSent || !_observing || !_validateDuration()) return false;
    final position = _player.position.value;
    final total = _player.duration.value;
    if (position <= Duration.zero || total <= Duration.zero || position > total) return false;

    final first = _lastGood == null;
    // Media3 may report playing and advancing audio on a black surface.
    // With a native witness, wait for a real frame before starting history.
    final frame = _evidence?.firstFrame;
    if (first && (_evidence?.armed ?? false) && frame == null) return false;
    final target = _seekTarget ?? (first && _restoring ? widget.start : null);
    if (target != null) {
      if (position == target) return false;
      if ((position - target).abs() > const Duration(seconds: 2)) {
        if (!_corrected) {
          _corrected = true;
          unawaited(_correctResume(target, _seekRevision));
        } else if (++_offTarget >= 2) {
          // A timed-out range seek is not evidence of a different cut. The
          // cinema resolver can try another rendition at the trusted bookmark.
          // Standalone callers still own their existing handoff rejection UI.
          if (widget.cinema != null && widget.onFailure != null) {
            _fail(ClipProblem.seekFailed);
          } else {
            _rejectTimeline();
          }
        }
        return false;
      }
      _seekTarget = null;
      _corrected = false;
      _offTarget = 0;
    } else if (first ? position <= widget.start : position <= _lastGood!.$1) {
      return false;
    }
    _idleSeconds = 0;
    _lastGood = (position, total);
    if (_readyTime case final elapsed?) {
      _readyTime = null;
      final observed = frame == null ? elapsed : _beforeArm + frame;
      if (widget.trial case final sample?) {
        Trial.event(
          'player',
          'first_frame',
          trace: sample.trace,
          ms: observed.inMilliseconds,
          metrics: {
            'reason': frame == null ? 12 : 11,
            'local': sample.local ? 1 : 0,
            'fresh': sample.fresh ? 1 : 0,
            'resumed': widget.start > Duration.zero ? 1 : 0,
          },
        );
      }
      widget.onPlaying?.call(observed);
    }
    widget.onCheckpoint?.call(position, total);
    if (_playing) unawaited(_evidence?.check(onVerified: widget.onVerified));
    if (first) {
      if (mounted && widget.preparing != null) setState(() {});
      _reportProgress();
    }
    return true;
  }

  void _checkEnding() {
    if (!_canPlay || _finished || !_playing || _scanning) return;
    _captionProgress(_player.position.value);
    if (_guarded) {
      if (!_checkpoint()) return;
    } else if (widget.onFailure != null) {
      final position = _player.position.value;
      final total = _player.duration.value;
      if (position > Duration.zero && (position > widget.start || _pendingSeek != null || _lastGood != null)) {
        _idleSeconds = 0;
        if (total > Duration.zero) {
          final first = _lastGood == null;
          _lastGood = (_clamp(position), total);
          if (first) _reportProgress();
        }
      }
    }
    // The video feed switches only at actual EOF. Its short clips should
    // never spend the last ten seconds covered by the drama countdown.
    if (_browsing || widget.videoParts || widget.onEnded == null || _stopNext || _audio || widget.isLive) return;
    final length = _player.duration.value;
    if (length <= Duration.zero) return;
    final tail = length > widget.skipEnding * 2 ? widget.skipEnding : Duration.zero;
    final left = length - tail - _player.position.value;
    final remaining =
        left > Duration.zero && left <= const Duration(seconds: 10) ? (left.inMilliseconds + 999) ~/ 1000 : null;
    if (_nextIn != remaining) setState(() => _nextIn = remaining);
    if (tail <= Duration.zero || left > Duration.zero) return;
    _finish();
    _showControls();
  }

  void _cancelNext() {
    if (!_nextVisible) return;
    setState(() {
      _stopNext = true;
      _nextIn = null;
    });
    widget.onCancelNext?.call();
  }

  void _finish() {
    if (_finished) return;
    if (_browsing) {
      _endedWhileBrowsing = true;
      return;
    }
    _finished = true;
    if (widget.onEnded == null && !widget.videoParts) return;
    _player.position.value = _player.duration.value;
    _reportProgress();
    if (widget.onEnded == null) return;
    if (_stopNext) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_browsing) {
        _endedWhileBrowsing = true;
      } else if (_canPlay && _finished && !_stopNext) {
        widget.onEnded?.call();
      }
    });
  }

  void _hideTimeline() {
    _hideTimer?.cancel();
    setState(() {
      _timelineFocused = false;
      if (!_audio) _visible = false;
    });
  }

  void _showControls() {
    _hideTimer?.cancel();
    // The voice strip owns the lower part of the screen until it closes.
    // A native pause event should not reveal a second layer behind it.
    setState(() => _visible = _voice == null && !_browsing);
    if (_voice != null) return;
    if (_playing && !_audio && !_scanning) {
      _hideTimer = Timer(const Duration(seconds: 3), () {
        if (_active) {
          setState(() {
            _visible = false;
            _timelineFocused = false;
          });
        }
      });
    }
  }

  Future<void> _pause({bool force = false}) async {
    if (!_active || (!_playing && !force) || _pausing) return;
    _pausing = true;
    try {
      await _player.pause();
    } on Exception {
      _fail();
    } finally {
      _pausing = false;
      final play = _playAfterPause;
      _playAfterPause = false;
      if (play && _canPlay) await _toggleIfPaused();
    }
  }

  Future<void> _toggle() async {
    if (!_active || _voice != null || (_loading && !_manuallyPaused)) return;
    if (_playing && !_manuallyPaused) {
      _manuallyPaused = true;
      widget.onPaused?.call(true);
      await _pause();
      return;
    }
    final wasPaused = _manuallyPaused;
    _manuallyPaused = false;
    if (wasPaused) widget.onPaused?.call(false);
    _idleSeconds = 0;
    _resumeChecks();
    if (!_active) return;
    try {
      if (_finished) {
        if (_guarded) _seekTarget = Duration.zero;
        await _nativeSeek(Duration.zero);
      }
      await _toggleIfPaused();
    } on Exception {
      _fail();
    }
  }

  Duration _clamp(Duration position) {
    final total = _player.duration.value;
    if (position.isNegative) return Duration.zero;
    return position > total ? total : position;
  }

  void _resetScan() {
    _scanTimer?.cancel();
    _previewTimer?.cancel();
    _scanKey = null;
    _dragging = false;
    _preview.value = null;
  }

  void _drag(Duration position) {
    if (!_active || _scanKey != null) return;
    if (!_dragging) {
      _dragging = true;
      _previewTimer?.cancel();
      _showControls();
    }
    _preview.value = _clamp(position);
  }

  void _scan(LogicalKeyboardKey key) {
    if (!_active || _player.duration.value <= Duration.zero || _dragging) return;
    final dir = key == LogicalKeyboardKey.arrowRight ? 1 : -1;
    _scanTimer?.cancel();
    _previewTimer?.cancel();
    _scanKey = key;
    void step(int seconds) {
      final start = _preview.value ?? _player.position.value;
      _preview.value = _clamp(start + Duration(seconds: dir * seconds));
    }

    step(10);
    _showControls();
    // Quantise repeat speed by elapsed time instead of the OEM repeat rate.
    _scanTimer = Timer(const Duration(milliseconds: 410), () {
      if (!_active || _scanKey != key) return;
      step(10);
      _scanTimer = Timer.periodic(const Duration(milliseconds: 235), (timer) {
        if (!_active || _scanKey != key) {
          timer.cancel();
          return;
        }
        step(
          timer.tick < 4
              ? 10
              : timer.tick < 10
              ? 20
              : 45,
        );
      });
    });
  }

  void _commitScan() {
    final target = _preview.value;
    if (!_scanning || target == null || !_active) return;
    _scanTimer?.cancel();
    _scanKey = null;
    _dragging = false;
    _pendingSeek = target;
    unawaited(_seek(target));
    _previewTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) {
        _preview.value = null;
        if (_nextIn != null) setState(() {});
      }
    });
  }

  // The pinned PlayerController drops the platform seek Future. Keep the
  // acknowledgement on every path, including resume correction and replay.
  Future<void> _nativeSeek(Duration target) =>
      const MethodChannel('com.ghosten.player/player').invokeMethod<void>('seekTo', target.inMilliseconds);

  Future<void> _correctResume(Duration target, int revision) async {
    try {
      await _nativeSeek(target);
    } on Exception {
      if (_active && revision == _seekRevision && _seekTarget == target) _fail(ClipProblem.seekFailed);
    }
  }

  Future<bool> _seek(Duration position) async {
    _captionProgress(position, force: true);
    if (!_active || _player.duration.value <= Duration.zero) return false;
    _nextIn = null;
    final target = _clamp(position);
    _idleSeconds = 0;
    final revision = ++_seekRevision;
    final previousTarget = _seekTarget;
    if (_guarded) {
      _seekTarget = target;
      _corrected = false;
      _offTarget = 0;
    }
    // Only an actual end event should consume the next-episode callback.
    if (target < _player.duration.value) _finished = false;
    _showControls();
    try {
      if (target != _player.position.value) await _nativeSeek(target);
      return _ownsPlayback && revision == _seekRevision;
    } on Exception {
      // The preview is also the baseline for repeated taps. Only undo the
      // failed gesture, never a newer drag, seek or a replacement session.
      if (!_active || revision != _seekRevision) return false;
      if (!_scanning && _preview.value == target) {
        _previewTimer?.cancel();
        _preview.value = null;
      }
      if (_seekTarget == target) _seekTarget = previousTarget;
      if (_pendingSeek == target) _pendingSeek = null;
      return false;
    }
  }

  void _reportProgress() {
    if (widget.isLive) return;
    final saved = _lastGood;
    if (_guarded && (saved == null || _incompatible)) return;
    final useVerified = (_guarded || _failed) && saved != null;
    final total = useVerified ? saved.$2 : _player.duration.value;
    if (total <= Duration.zero) return;
    if (widget.onFailure != null &&
        !_finished &&
        saved == null &&
        (widget.onRoute != null || _player.position.value <= widget.start)) {
      return;
    }
    final position =
        _finished
            ? total
            : useVerified
            ? saved.$1
            : _clamp(_player.position.value);
    if (_lastReported == (position, total)) return;
    _lastReported = (position, total);
    widget.onProgress(position, total);
  }

  void _onPop(bool didPop, Object? result) {
    if (!didPop || _leaving) return;
    _leaving = true;
    if (!_failed) _reportProgress();
    if (!_failed && _playing && !_pausing) unawaited(_player.pause().catchError((Object _) {}));
  }

  Future<void> _selectRoute() async {
    if (!_failed) _reportProgress();
    if (await widget.onRoute!(_manuallyPaused)) _leaving = true;
  }

  bool get _canChoose => _active && !_background && _deferred == null && (widget.sessionActive?.call() ?? true);

  void _restoreTracks() {
    final prefs = widget.preferences;
    if (prefs == null || !_sourceSent || _choosing || !_canChoose) return;
    final groups = _player.trackGroup.value;
    void apply(String type, List<MediaTrack> group) {
      if (_appliedTracks.contains(type)) return;
      final target = prefs.match(type, group);
      if (target == null) return;
      // setTrack itself produces tracksChanged. Never re-apply an override
      // on the echo, or when a manual selection supersedes this one.
      _appliedTracks.add(type);
      if (target.id == null ? !group.any((t) => t.selected) : group.any((t) => t.id == target.id && t.selected)) return;
      unawaited(
        _player.setTrack(type, target.id).catchError((Object _) {
          // Keep the native default if this rendition has just disappeared.
        }),
      );
    }

    apply('audio', groups.audio);
    apply('sub', groups.sub);
    apply('video', groups.video);
  }

  // Replaying a line must not write the user's season preferences. Use media
  // time, not a wall timer, so a pause or a long rebuffer preserves the line.
  Duration? _untilCaption;
  String? _temporaryCaption;
  bool _rewound = false;
  Future<void> _replayCaption(Duration until) async {
    final tracks = _player.trackGroup.value.sub;
    if (!_canChoose || until <= Duration.zero) return;
    if (_untilCaption != null) {
      _untilCaption = until;
      _rewound = false;
      return;
    }
    if (tracks.any((t) => t.selected)) return;
    final track = chineseSubtitles(tracks);
    if (track == null) return;
    _appliedTracks.add('sub');
    _temporaryCaption = track.id;
    _untilCaption = until;
    _rewound = false;
    try {
      await _player.setTrack('sub', track.id);
    } catch (_) {
      _untilCaption = null;
      _temporaryCaption = null;
    }
  }

  void _captionProgress(Duration position, {bool force = false}) {
    final end = _untilCaption;
    if (end == null) return;
    if (position < end) _rewound = true;
    if (!force && (!_rewound || position < end)) return;
    _untilCaption = null;
    final id = _temporaryCaption;
    _temporaryCaption = null;
    if (!_ownsPlayback || _player.trackGroup.value.sub.any((t) => t.selected && t.id != id)) return;
    unawaited(_player.setTrack('sub', null).catchError((Object _) {}));
  }

  Future<void> _selectTrack(String type, MediaTrack? track) async {
    if (type == 'sub') {
      _untilCaption = null;
      _temporaryCaption = null;
    }
    if (!_canChoose) return;
    _appliedTracks.add(type);
    await _player.setTrack(type, track?.id);
    if (!_canChoose) return;
    widget.preferences?.selectTrack(type, track);
    widget.onPreferencesChanged?.call();
  }

  String _trackLabel(MediaTrack track, int index) {
    for (final value in [track.name, track.label]) {
      final text = value?.trim() ?? '';
      if (text.isNotEmpty &&
          !RegExp(r'://|[/\\?&=]|cookie|authorization|[\x00-\x1f]', caseSensitive: false).hasMatch(text)) {
        return text;
      }
    }
    if (track.type == 'video' && (track.averageBitrate ?? 0) > 0) {
      return '${(track.averageBitrate! / 1000000).toStringAsFixed(1)} Mbps';
    }
    return '轨道 ${index + 1}';
  }

  Future<void> _browse() async {
    if (_leaving || _choosing || _browsing || _background || _voice != null) return;
    final entries = widget.playbackList?.call() ?? PlaybackList(0, [widget.title], audio: _audio);
    final visible = _visible;
    final focused = _timelineFocused;
    _hideTimer?.cancel();
    _resetScan();
    _endedWhileBrowsing = false;
    setState(() {
      _browsing = true;
      _visible = false;
      _timelineFocused = false;
    });
    bool valid() => mounted && !_leaving && !_background && (widget.sessionActive?.call() ?? true);
    PlaybackChoice? selection;
    try {
      selection = await showPlaybackBrowser(
        context,
        entries,
        valid: valid,
        lines: _audio ? _lines : const {},
        currentLine: _audio ? _lyricLine.value : 0,
        info: _audio ? widget.audioSubtitle : widget.synopsis,
      );
    } finally {
      if (mounted) setState(() => _browsing = false);
    }
    if (!mounted || !valid() || !(ModalRoute.isCurrentOf(context) ?? false)) return;
    if (selection != null && selection.index != entries.current && widget.onChannel != null) {
      _reportProgress();
      widget.onChannel!(selection.index - entries.current);
      return;
    }
    _resumeChecks();
    if (!_active) return;
    if (selection?.seek case final point?) {
      _endedWhileBrowsing = false;
      await _seek(point);
      return;
    }
    if (_endedWhileBrowsing && _canPlay) {
      _endedWhileBrowsing = false;
      if (_finished) {
        if (!_stopNext) widget.onEnded?.call();
      } else {
        _finish();
      }
    } else if (visible || _audio || _manuallyPaused) {
      _timelineFocused = focused;
      _showControls();
    }
  }

  Future<void> _options({bool directRoute = false}) async {
    if (_leaving || _choosing || _finished) return;
    _resetScan();
    final onlyRoutes = _failed || _loading || _preparing;
    if (onlyRoutes && widget.onRoute == null && widget.actions.isEmpty) return;
    _choosing = true;
    final resume = _active && (_playing || _preparing || (_loading && !_manuallyPaused));
    try {
      if (onlyRoutes) {
        if (widget.actions.isEmpty || directRoute && widget.onRoute != null) {
          await _selectRoute();
          return;
        }
        final actions = widget.actions;
        final routes = widget.onRoute != null;
        final choice = await showPlaybackMenu(
          context,
          title: '播放选项',
          initial: 0,
          rows: [
            if (routes) (label: widget.videoParts ? '清晰度' : '播放版本', current: false),
            for (final action in actions) (label: action.label, current: false),
          ],
        );
        if (choice == null || !_canChoose) return;
        if (routes && choice == 0) {
          await _selectRoute();
        } else {
          actions[choice - (routes ? 1 : 0)].select();
        }
        return;
      }
      if (resume) await _pause();
      if (!_active || _deferred != null) return;
      // The current stream can expose independent rendition, audio and
      // subtitle groups. A track id of null disables the group in Media3,
      // so never fabricate an "automatic" video id.
      final tracks = _player.trackGroup.value;
      const speeds = [.75, 1.0, 1.25, 1.5, 2.0];
      final groups = <String, List<({String label, bool current, Future<void> Function() select})>>{};
      void trackOptions(String name, List<MediaTrack> source, {bool captions = false}) {
        final usable = selectableTracks(source);
        if (usable.isEmpty && !(captions && source.any((t) => t.selected))) return;
        groups[name] = [
          for (final (i, t) in usable.indexed)
            (label: _trackLabel(t, i), current: t.selected, select: () => _selectTrack(t.type, t)),
          if (captions)
            (label: '关闭字幕', current: !source.any((t) => t.selected), select: () => _selectTrack('sub', null)),
        ];
      }

      if (!_audio) trackOptions('画质', tracks.video);
      trackOptions('音轨', tracks.audio);
      if (!_audio) trackOptions('字幕', tracks.sub, captions: true);
      if (!widget.isLive) {
        groups['播放速度'] = [
          for (final rate in speeds)
            (
              label: '$rate ×',
              current: rate == _speed,
              select: () async {
                await _player.setPlaybackSpeed(rate);
                _speed = rate;
              },
            ),
        ];
      }
      final prefs = widget.preferences;
      if (prefs != null) {
        groups['本季播放偏好'] = [
          for (final save in [false, true])
            (
              label:
                  save
                      ? '记住手选版本、音轨、字幕和画质'
                      : prefs.enabled
                      ? '清除偏好，仅本集生效'
                      : '仅本集生效',
              current: prefs.enabled == save,
              select: () async {
                if (!_canChoose) return;
                prefs.remember(save);
                widget.onPreferencesChanged?.call();
              },
            ),
        ];
      }
      final hasRoute = widget.onRoute != null;
      final actions = widget.actions;
      final choices = <({String label, bool current})>[
        if (hasRoute)
          (
            label:
                '${widget.videoParts
                    ? '清晰度'
                    : _guarded
                    ? '播放版本'
                    : '播放线路'}    ${widget.routeLabel ?? ''}',
            current: false,
          ),
        for (final action in actions) (label: action.label, current: false),
        for (final item in groups.entries)
          (
            label: [
              item.key,
              if (item.key == '本季播放偏好')
                prefs!.enabled ? '已开启' : '未开启'
              else
                ...item.value.where((e) => e.current).take(1).map((e) => e.label),
            ].join('    '),
            current: false,
          ),
      ];
      if (choices.isEmpty) return;
      int initial = 0;
      while (_active && !_background && _deferred == null) {
        if (!mounted) return;
        final choice = await showPlaybackMenu(context, title: '播放选项', rows: choices, initial: initial);
        if (!_active || choice == null || _background || _deferred != null) return;
        initial = choice;
        if (hasRoute && choice == 0) {
          await _selectRoute();
          continue;
        }
        final offset = choice - (hasRoute ? 1 : 0);
        if (offset < actions.length) {
          _reportProgress();
          actions[offset].select();
          return;
        }
        final group = groups.entries.elementAt(offset - actions.length);
        final selected = group.value.indexWhere((e) => e.current);
        if (!mounted) return;
        final index = await showPlaybackMenu(
          context,
          title: group.key,
          initial: selected < 0 ? 0 : selected,
          rows: [for (final row in group.value) (label: row.label, current: row.current)],
        );
        if (index == null) continue;
        if (_active && !_background && _deferred == null) await group.value[index].select();
        return;
      }
    } on Exception {
      if (_active) _showControls();
    } finally {
      _choosing = false;
      _resumeChecks();
      if (_active && !_background && resume && !_manuallyPaused) await _toggleIfPaused();
    }
  }

  Future<void> _toggleIfPaused() async {
    // A quick second press is an explicit new intent. Let the pending
    // native pause finish first, then recheck foreground, menu and owner.
    if (_pausing) {
      _playAfterPause = true;
      return;
    }
    if (!_canPlay) return;
    try {
      await _player.play();
    } on Exception {
      _fail();
    }
  }

  static final _okKeys = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.mediaPlayPause,
  };

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (_leaving || _voice != null || _browsing) return KeyEventResult.ignored;
    if (event is KeyDownEvent && !RemoteHold.accepts(event.logicalKey)) _videoHold.cancel();
    final recoveryDirection =
        _failed &&
        (event.logicalKey == LogicalKeyboardKey.arrowLeft || event.logicalKey == LogicalKeyboardKey.arrowRight) &&
        _recovery.length > 1;
    if (!recoveryDirection &&
        !_choosing &&
        !_scanning &&
        !_background &&
        widget.onVideoKey?.call(event, _reportProgress, _failed) == KeyEventResult.handled) {
      return KeyEventResult.handled;
    }
    final key = event.logicalKey;
    // Center opens the selected row immediately in split view. Only fullscreen
    // waits for key-up to distinguish a tap from the menu fallback.
    if (widget.videoParts &&
        !widget.videoSplit &&
        !_failed &&
        !_scanning &&
        !_choosing &&
        !_background &&
        RemoteHold.accepts(key)) {
      if (event is! KeyRepeatEvent) _okHeld.value = event is KeyDownEvent && !event.synthesized;
      _videoHold.handle(
        event,
        onTap: () {
          if (!_visible) _showControls();
          unawaited(_toggle());
        },
        onHold: () {
          if (!mounted) return;
          _okHeld.value = false;
          if (!widget.videoSplit && !_failed && _active) unawaited(_options());
        },
      );
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      if (_okKeys.contains(key)) {
        _okHeld.value = false;
        return KeyEventResult.handled;
      }
      if (key != _scanKey) return KeyEventResult.ignored;
      if (event.synthesized || _background) {
        _resetScan();
        return KeyEventResult.handled;
      }
      _commitScan();
      return KeyEventResult.handled;
    }
    if (_scanning &&
        event is KeyDownEvent &&
        key != LogicalKeyboardKey.arrowLeft &&
        key != LogicalKeyboardKey.arrowRight) {
      _resetScan();
      _showControls();
      return KeyEventResult.handled;
    }
    switch (key) {
      case LogicalKeyboardKey.goBack:
      case LogicalKeyboardKey.gameButtonB:
      case LogicalKeyboardKey.browserBack:
      case LogicalKeyboardKey.escape:
        if (event is KeyDownEvent) {
          if (_timelineFocused) {
            _hideTimeline();
          } else if (_nextVisible) {
            _cancelNext();
          } else {
            Navigator.of(context).pop();
          }
        }
      case LogicalKeyboardKey.mediaPause:
      case LogicalKeyboardKey.mediaPlay:
        if (event is KeyDownEvent && _ownsPlayback && !_background && !_choosing) {
          if (key == LogicalKeyboardKey.mediaPause && !_manuallyPaused) {
            _manuallyPaused = true;
            widget.onPaused?.call(true);
            if (_sourceSent) unawaited(_pause(force: true));
            _showControls();
          } else if (key == LogicalKeyboardKey.mediaPlay && (_manuallyPaused || (!_playing && !_loading))) {
            unawaited(_toggle());
          }
        }
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.gameButtonA:
      case LogicalKeyboardKey.space:
      case LogicalKeyboardKey.mediaPlayPause:
        if (event is KeyDownEvent) {
          if (_failed) {
            final action = _recovery[_failedButton];
            setState(() => _failedButton = 0);
            action.run();
          } else {
            _okHeld.value = true;
            if (!_visible) _showControls();
            unawaited(_toggle());
          }
        }
      case LogicalKeyboardKey.arrowLeft:
      case LogicalKeyboardKey.arrowRight:
        if (_failed) {
          if (event is KeyDownEvent) {
            setState(() => _failedButton = key == LogicalKeyboardKey.arrowLeft ? 0 : _recovery.length - 1);
          }
          return KeyEventResult.handled;
        }
        if (_preparing || (_loading && (widget.onRoute != null || widget.remote != null))) {
          if (key == LogicalKeyboardKey.arrowRight && event is KeyDownEvent) {
            unawaited(_options(directRoute: widget.remote != null));
          }
          return KeyEventResult.handled;
        }
        if (widget.isLive) {
          _showControls();
          return KeyEventResult.handled;
        }
        if (_audio && !_timelineFocused) {
          if (event is KeyDownEvent) {
            if (key == LogicalKeyboardKey.arrowLeft) {
              unawaited(_seek(Duration.zero));
            } else if (widget.onChannel != null) {
              _reportProgress();
              widget.onChannel!(1);
            }
          }
        } else if (_audio) {
          _pendingSeek = _clamp(
            (event is KeyDownEvent ? _player.position.value : _pendingSeek ?? _player.position.value) +
                Duration(seconds: key == LogicalKeyboardKey.arrowLeft ? -5 : 5),
          );
          unawaited(_seek(_pendingSeek!));
        } else if (event is KeyDownEvent) {
          _scan(key);
        }
      case LogicalKeyboardKey.contextMenu:
        if (event is KeyDownEvent) unawaited(_options());
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.channelUp:
      case LogicalKeyboardKey.channelDown:
      case LogicalKeyboardKey.mediaTrackNext:
      case LogicalKeyboardKey.mediaTrackPrevious:
        if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
          if (!widget.isLive && (_audio || widget.playbackList != null || key == LogicalKeyboardKey.arrowUp)) {
            if (event is KeyDownEvent) {
              if (key == LogicalKeyboardKey.arrowDown) {
                unawaited(_browse());
              } else if (_active) {
                if (_timelineFocused) {
                  unawaited(_options());
                } else {
                  _timelineFocused = true;
                  _showControls();
                }
              }
            }
            return KeyEventResult.handled;
          }
        }
        if (widget.onChannel != null && event is KeyDownEvent) {
          _reportProgress();
          final previous =
              key == LogicalKeyboardKey.arrowUp ||
              key == LogicalKeyboardKey.channelDown ||
              key == LogicalKeyboardKey.mediaTrackPrevious;
          widget.onChannel!(previous ? -1 : 1);
          return KeyEventResult.handled;
        }
        if (widget.onChannel == null && key == LogicalKeyboardKey.arrowDown && event is KeyDownEvent) {
          unawaited(_options());
        } else if (_active) {
          _showControls();
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  int _failedButton = 0;
  List<({String label, VoidCallback run})> get _recovery => [
    if (widget.onRetry != null)
      (
        label: '重试',
        run: () {
          _leaving = true;
          widget.onRetry!();
        },
      )
    else
      (label: '返回', run: () => Navigator.of(context).pop()),
    if (widget.onRoute != null)
      (label: widget.videoParts ? '更改清晰度' : '换个版本', run: () => unawaited(_options(directRoute: true))),
  ];

  Widget _failureView() => PlaybackStage(
    title: widget.title,
    failure:
        widget.onRetry == null
            ? '暂时无法播放'
            : _incompatible
            ? '此版本时长或进度不一致'
            : [_problem!.message, if (widget.routeLabel != null) widget.routeLabel!].join('  ·  '),
    actions: _recovery,
    selected: _failedButton,
  );

  void _focusChanged(bool focused) {
    if (!focused) _videoHold.cancel();
    if (focused || !_active) return;
    _okHeld.value = false;
    if (_scanning) {
      _resetScan();
      _showControls();
    }
  }

  @override
  Widget build(BuildContext context) {
    final player = _buildPlayer(context);
    if (widget.remote != null) return player;
    return VoiceSurface(
      capture: _captureVoice,
      child: Focus(autofocus: true, onKeyEvent: _onKey, onFocusChange: _focusChanged, child: player),
    );
  }

  Widget _buildPlayer(BuildContext context) {
    // Media3 inserts its SurfaceView underneath Flutter's root view.
    // Keep the same opaque panel from URL resolution through decoder startup.
    // A real pause, rebuffer or already-playing video still uses normal controls.
    final cover = _preparing ? widget.preparing : null;
    return PopScope<Object?>(
      canPop: !_nextVisible && !_scanning && !_timelineFocused,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          if (_timelineFocused) {
            _hideTimeline();
          } else if (_scanning) {
            _resetScan();
            _showControls();
          } else if (_nextVisible) {
            _cancelNext();
          }
        }
        _onPop(didPop, result);
      },
      child: Material(
        type: MaterialType.transparency,
        textStyle: _audio ? type(14) : const TextStyle(color: Colors.white, fontSize: 14),
        child:
            _failed
                ? _failureView()
                : Stack(
                  fit: StackFit.expand,
                  children: [
                    Positioned(
                      left: widget.videoSplit ? 0 : widget.videoWindow?.left ?? 0,
                      top: widget.videoSplit ? 0 : widget.videoWindow?.top ?? 0,
                      right: widget.videoWindow == null ? 0 : null,
                      bottom: widget.videoWindow == null ? 0 : null,
                      width: widget.videoWindow?.width,
                      height: widget.videoWindow?.height,
                      child: PlayerPlatformView(
                        playerType: PlayerType.media3,
                        initialized: _start,
                        initializeFailed: (_) {
                          if (_active) {
                            Trial.event('player', 'init_error', trace: widget.trial?.trace, status: 'error');
                            _fail();
                          }
                        },
                      ),
                    ),
                    if (cover != null)
                      cover
                    else ...[
                      if (_audio) _audioScene(),
                      if (!_browsing && _voice == null && _loading && !_manuallyPaused && !_choosing)
                        PlaybackBuffer(hint: widget.loadingHint),
                      GestureDetector(behavior: HitTestBehavior.opaque, onTap: _toggle, onLongPress: _options),
                      if (_nextVisible) _nextEpisode(),
                      if (_voice == null && widget.notice != null)
                        Align(
                          alignment: const Alignment(0, -.74),
                          child: Text(
                            widget.notice!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type(15).copyWith(shadows: const [Shadow(blurRadius: 12)]),
                          ),
                        ),
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: IgnorePointer(
                          ignoring: !_visible,
                          child: TvTween(
                            value: _visible ? 1 : 0,
                            duration: _visible ? TvLift.enter : TvLift.leave,
                            curve: TvLift.easing,
                            child: RepaintBoundary(child: _controls(context)),
                            builder:
                                (_, t, child) =>
                                    t == 0
                                        ? const SizedBox.shrink()
                                        : Transform.translate(
                                          offset: Offset(0, 6 * (1 - t)),
                                          child: Opacity(opacity: t, child: child),
                                        ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
      ),
    );
  }

  // Don't rebuild text or the halo on every native player progress event.
  // A binary search also handles seeks backwards across large LRC files.
  void _syncAudio() {
    final pos = _player.position.value;
    if (widget.audioMotion) _washSecond.value = pos.inSeconds;
    var lower = 0;
    var upper = _times.length;
    while (lower < upper) {
      final middle = (lower + upper) ~/ 2;
      if (_times[middle] <= pos.inMilliseconds) {
        lower = middle + 1;
      } else {
        upper = middle;
      }
    }
    _lyricLine.value = lower - 1;
  }

  Widget _audioScene() {
    final tint = AlbumArt.tint(widget.title);
    final motion = widget.audioMotion && !MediaQuery.disableAnimationsOf(context);
    final lyrics = _times.isNotEmpty;
    return Stack(
      fit: StackFit.expand,
      children: [
        // Retain the background. Move only the local pool of light behind
        // the record rather than interpolating a screen-sized shader.
        RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(-.39, -.21),
                radius: 1.51,
                colors: [Color.lerp(tint, Colors.white, .1)!, tint, ink],
                stops: const [0, .32, 1],
              ),
            ),
          ),
        ),
        if (motion)
          Positioned(
            top: -54,
            left: -65,
            width: 450,
            height: 450,
            child: ValueListenableBuilder<int>(
              valueListenable: _washSecond,
              child: const RepaintBoundary(
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: RadialGradient(colors: [Color(0x37ffffff), Color(0x00ffffff)])),
                ),
              ),
              builder:
                  (_, second, halo) => TvTween(
                    value: (second % 24 - 12).abs() / 12,
                    duration: const Duration(seconds: 1),
                    curve: Curves.linear,
                    child: halo,
                    builder: (_, d, child) => Transform.translate(offset: Offset(d * 240, d * 110), child: child),
                  ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(68, 36, 56, 118),
          child: Row(
            children: [
              Container(
                height: 302,
                width: 302,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13),
                  boxShadow: const [BoxShadow(color: Colors.black38, offset: Offset(0, 18), blurRadius: 34)],
                ),
                child: AlbumArt(title: widget.title),
              ),
              const SizedBox(width: 62),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      maxLines: lyrics ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: type(lyrics ? 33 : 43, bold: true),
                    ),
                    if (widget.audioSubtitle case final subtitle?) ...[
                      const SizedBox(height: 9),
                      Text(
                        subtitle,
                        style: type(18, color: Colors.white70),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                    if (lyrics) ...[
                      const SizedBox(height: 32),
                      ValueListenableBuilder<int>(
                        valueListenable: _lyricLine,
                        builder: (context, index, child) {
                          String line(int i) => i >= 0 && i < _times.length ? _lines[_times[i]]! : '';
                          return TvTween(
                            key: ValueKey(index),
                            value: 1,
                            begin: motion ? 0 : 1,
                            builder:
                                (_, d, child) => Transform.translate(
                                  offset: Offset(0, 9 * (1 - d)),
                                  child: Opacity(opacity: .42 + .58 * d, child: child),
                                ),
                            child: SizedBox(
                              width: double.infinity,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    line(index - 1),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: type(18, color: Colors.white54),
                                  ),
                                  const SizedBox(height: 11),
                                  Text(
                                    line(index),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: type(26, bold: true),
                                  ),
                                  const SizedBox(height: 11),
                                  Text(
                                    line(index + 1),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: type(18, color: Colors.white54),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _nextEpisode() => Positioned(
    right: 48,
    bottom: 157,
    child: GestureDetector(
      onTap: _cancelNext,
      child: TvTween(
        begin: 0,
        value: 1,
        duration: TvLift.enter,
        curve: TvLift.easing,
        builder: (_, t, child) => Transform.translate(offset: Offset(0, 8 * (1 - t)), child: child),
        child: TvGlass(
          tint: const Color(0xcc121519),
          radius: 18,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 330),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ['下一集', if (widget.nextTitle?.isNotEmpty ?? false) widget.nextTitle!].join('   '),
                    style: type(17, bold: true),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 5),
                  Text('$_nextIn 秒后播放     返回取消', style: type(13, color: muted)),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _controls(BuildContext context) {
    final action =
        _finished
            ? '重播'
            : _playing
            ? '暂停'
            : '继续';
    // Audio titles are already present in the artwork pane.
    final showButton = !_loading || _manuallyPaused;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Color(0xa0000000), Color(0xe8000000)],
          stops: [0, .51, 1],
        ),
      ),
      child: Padding(
        // PlayerProgressView includes 12 logical pixels on both edges.
        padding: const EdgeInsets.fromLTRB(36, 60, 36, 26),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  if (showButton) ...[
                    _controlIcon(
                      _finished
                          ? TvIcons.replay_rounded
                          : _playing && !_manuallyPaused
                          ? TvIcons.pause_rounded
                          : TvIcons.play_arrow_rounded,
                      _manuallyPaused && !_finished ? '继续' : action,
                      _toggle,
                    ),
                    const SizedBox(width: 14),
                  ],
                  if (!_audio)
                    Expanded(
                      child: Text(
                        widget.title,
                        style: type(21, bold: true),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (widget.isLive) ...[const SizedBox(width: 14), Text('直播', style: type(14, color: muted))],
                ],
              ),
            ),
            if (!widget.isLive) ...[
              const SizedBox(height: 10),
              if (_audio)
                Theme(
                  data: Theme.of(context).copyWith(colorScheme: const ColorScheme.dark(primary: Colors.white)),
                  child: TvLift(
                    focused: _timelineFocused,
                    motion: widget.audioMotion,
                    scale: 1.01,
                    radius: 14,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      child: PlayerProgressView(
                        _progress,
                        thickness: _timelineFocused ? 5.5 : 3.5,
                        scalable: false,
                        seekEnd: _seek,
                      ),
                    ),
                  ),
                )
              else
                _Timeline(
                  player: _player,
                  source: _previewSource,
                  preview: _preview,
                  drag: _drag,
                  commit: _commitScan,
                  cancel: () {
                    _resetScan();
                    _showControls();
                  },
                ),
            ],
          ],
        ),
      ),
    );
  }

  // OK toggles the one visible transport action. Menu and long touch
  // open options without suggesting a second horizontal focus target.
  Widget _controlIcon(IconData icon, String label, VoidCallback tap) => Semantics(
    label: label,
    button: true,
    child: GestureDetector(
      onTap: tap,
      behavior: HitTestBehavior.opaque,
      child: ValueListenableBuilder<bool>(
        valueListenable: _okHeld,
        builder:
            (_, pressed, child) => TvLift(
              focused: true,
              pressed: pressed,
              scale: 1.025,
              radius: 19,
              rim: false,
              shadow: false,
              child: child!,
            ),
        child: TvGlass(
          radius: 19,
          tint: const Color(0xf2ffffff),
          bright: true,
          child: SizedBox.square(dimension: 37, child: Icon(icon, size: 23, color: const Color(0xff121318))),
        ),
      ),
    ),
  );
}
