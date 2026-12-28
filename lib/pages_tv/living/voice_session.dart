import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'agent_client.dart';
import 'art.dart';
import 'motion.dart';
import 'naming_index.dart';
import 'trial.dart';
import 'voice_audio.dart';

Future<Data?> voicePair(String owner) async {
  String? raw;
  try {
    raw = await NamingIndex.storage.invokeMethod<String>('pair');
  } on MissingPluginException {
    return null;
  }
  if (raw == null) return null;
  final pair = jsonDecode(raw) as Data;
  return pair['owner'] == owner ? pair : null;
}

enum _VoiceProvider { qwen, doubao }

// Keep the provider identity for protocol negotiation only. Speech content
// from the user stays verbatim. Model self-introductions are not UI labels.
String assistantCaption(String text) =>
    text.replaceAll(RegExp(r'(?:通义)?千问|豆包|\b(?:qwen(?:[\d.]+)?(?:-[\w.-]+)?|doubao)\b', caseSensitive: false), '语音助手');

typedef VoiceFactory =
    VoiceSession Function(
      String,
      bool Function(),
      void Function(String, String),
      Future<Data> Function(String, Data),
      void Function(String?),
    );

enum VoiceStage { connecting, listening, thinking, answering }

class VoiceSession with WidgetsBindingObserver {
  VoiceSession(this.owner, this.active, this.event, this.tool, this.ended);
  final String owner;
  final bool Function() active;
  final void Function(String type, String text) event;
  final Future<Data> Function(String name, Data args) tool;
  final void Function(String? error) ended;
  final caption = ValueNotifier<String>('正在连接…');
  final level = ValueNotifier<double>(0);
  final stage = ValueNotifier(VoiceStage.connecting);
  final _audio = VoiceAudio();
  final _trace = Trial.trace();
  final _sessionTime = Stopwatch();
  final _recognition = Stopwatch();
  final _reply = Stopwatch();
  bool _timedOut = false;
  void _firstReply(int reason) {
    if (!_reply.isRunning) return;
    _reply.stop();
    Trial.event('voice', 'reply', trace: _trace, ms: _reply.elapsedMilliseconds, metrics: {'reason': reason});
  }

  final _queue = Queue<Uint8List>();
  AgentTransport? _api;
  String? get pairedGrant => _api?.grant;
  Socket? _socket;
  StreamSubscription<Uint8List>? _frames;
  StreamSubscription<String>? _lines;
  Timer? _limit, _idle, _guard, _pump;
  _VoiceProvider? _provider;
  bool _closed = false, _talk = false, _receiving = false, _speaking = false, _checking = false;
  int _tick = 0, _drainId = 0, _turn = 0;
  bool get _valid => !_closed && active();
  bool get speaking => _speaking;
  String _heard = '';
  bool screenContext = false;
  int _localTurn = -1;
  bool _acceptOutcomes = false;
  final _decisionTime = Stopwatch();

  // The paired PC can audit a local result even if Qwen never calls a tool.
  // No card, title, spoken text or viewing position travels back from the TV.
  // Local round-trip only. A returned explanation is not evidence of playback.
  void controlled(int action, String status) {
    if (_turn == 0) return;
    Trial.event(
      'voice',
      'control',
      trace: _trace,
      status: status,
      ms: _decisionTime.elapsedMilliseconds,
      metrics: {'code': action},
    );
  }

  void outcome(String action, String status, String reason, int count) {
    if (!_valid || _receiving || _turn == 0) return;
    final ms = _decisionTime.elapsedMilliseconds;
    Trial.event(
      'voice',
      'decision',
      trace: _trace,
      ms: ms,
      status: switch (status) {
        'ok' => 'ok',
        'pending' => 'start',
        'failed' => 'error',
        'cancelled' => 'cancel',
        _ => 'skip',
      },
      metrics: {
        'count': count,
        'code': const ['search', 'play', 'screen'].indexOf(action) + 1,
        'reason':
            const [
              'searching',
              'matched',
              'selected',
              'no_match',
              'multiple',
              'episode',
              'connection',
              'uncertain',
              'interrupt',
              'control',
              'suggestion',
              'rejected',
            ].indexOf(reason) +
            1,
      },
    );
    if (_acceptOutcomes) {
      _send({
        'type': 'outcome',
        'turn': _turn,
        'action': action,
        'status': status,
        'reason': reason,
        'count': count,
        'ms': ms,
      });
    }
  }

  // Once a local command is accepted the provider cannot narrate an
  // unverified result over it, or leak the next reply into playback.
  void localResponse() {
    if (_closed) return;
    _firstReply(3);
    _localTurn = _turn;
    if (_speaking) _interrupt();
    stage.value = VoiceStage.listening;
    level.value = 0;
  }

  String? _pendingSpeech;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached || state == AppLifecycleState.hidden) {
      stop();
    }
  }

  void _timeout(int seconds, [String? cause]) {
    _idle?.cancel();
    _idle = Timer(Duration(seconds: seconds), () {
      _timedOut = cause != null;
      stop(cause);
    });
  }

  // Pin the PC's choice before requesting access to the microphone. A change
  // during setup must never send queued audio to the other provider.
  @protected
  bool acceptCapabilities(Data flags, String grant) {
    final provider = _VoiceProvider.values.where((p) => p.name == flags['voiceProvider']).firstOrNull;
    if (!_valid || _provider != null) {
      stop();
    } else if (flags['grantRef'] != grant) {
      stop('请重新配对家庭电脑');
    } else if (flags['voiceConfigured'] == false && provider != null) {
      stop('请在家庭电脑配置语音服务');
    } else if (flags['voice275'] != true) {
      stop('请检查电脑端的联网查名授权');
    } else if (provider == null || flags['voiceConfigured'] != true) {
      stop('请更新家庭电脑的语音服务');
    } else {
      _provider = provider;
      caption.value = '正在准备麦克风…';
      return true;
    }
    return false;
  }

  Future<void> start() async {
    if (_closed || _sessionTime.isRunning) return;
    if (!active()) return stop();
    _sessionTime.start();
    WidgetsBinding.instance.addObserver(this);
    _timeout(12, '连接家庭电脑超时');
    try {
      final pair = await voicePair(owner);
      if (!_valid) return stop();
      if (pair == null) return stop('请先配对家庭电脑');
      final api = _api = AgentTransport(pair);
      if (!acceptCapabilities(await api.capabilities(), api.grant)) return;
      _timeout(45, '麦克风授权超时');
      _frames = _audio.frames.listen(_frame, onError: _failure, onDone: () => stop());
      await _audio.start();
      if (!_valid) return stop();
      caption.value = '正在连接…';
      _timeout(12, '语音连接超时');
      _limit = Timer(const Duration(seconds: 115), () => stop());
      const proto = 'ghosten-voice-v1';
      final req = await api.client.getUrl(Uri.parse('https://${api.name}:${api.port}/v1/voice'));
      req.followRedirects = false;
      req.headers.set('Connection', 'Upgrade');
      req.headers.set('Upgrade', proto);
      req.headers.set('X-Voice-Outcome', '1');
      if (screenContext) req.headers.set('X-Voice-Context', '1');
      req.headers.set('X-Grant-Ref', api.grant);
      req.headers.set('X-Trial-Trace', _trace);
      req.headers.set('X-Voice-Providers', _VoiceProvider.values.map((p) => p.name).join(','));
      final res = await req.close().timeout(const Duration(seconds: 5));
      if (res.statusCode != 101 || res.headers.value('upgrade') != proto) {
        await res.listen(null).cancel();
        return stop(res.statusCode == 409 ? '语音还在退出，请稍后再试' : '请检查家庭电脑的语音服务');
      }
      _acceptOutcomes = res.headers.value('X-Voice-Outcome') == '1';
      final wire = await res.detachSocket();
      if (!_valid) {
        wire.destroy();
        return stop();
      }
      _socket = wire;
      wire.setOption(SocketOption.tcpNoDelay, true);
      unawaited(wire.done.then<void>((_) {}, onError: _failure));
      _lines = wire
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(handleAgentLine, onError: _failure, onDone: () => stop(_heard.isEmpty ? '语音连接已结束' : null));
      _guard = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(_check()));
      _send({'type': 'ping', 'aec': _audio.aec});
    } on Object catch (e) {
      _failure(e);
    }
  }

  Future<void> _check() async {
    if (_checking || _closed) return;
    _checking = true;
    try {
      if (!_valid || (await voicePair(owner))?['grantRef'] != _api?.grant) return stop();
      _send({'type': 'ping', 'aec': _audio.aec});
    } on Object {
      stop();
    } finally {
      _checking = false;
    }
  }

  void _failure(Object e) {
    if (e is TimeoutException) _timedOut = true;
    stop(switch (e) {
      PlatformException(code: 'permission') => '请在电视设置中允许麦克风权限',
      PlatformException(code: 'busy') => '麦克风正被占用',
      PlatformException() => '麦克风或扬声器暂不可用',
      _ => '无法连接语音服务，请检查家庭电脑',
    });
  }

  void _send(Data msg) {
    if (!_valid) return;
    try {
      _socket?.add(utf8.encode('${jsonEncode(msg)}\n'));
    } on Object catch (e) {
      _failure(e);
    }
  }

  bool _onset = false;
  void _frame(Uint8List bytes) {
    if (!_valid) return stop();
    if (_queue.length >= 350) return stop('连接较慢，请再说一次');
    if (!_onset) {
      _onset = VoiceAudio.level(bytes) > .025;
      if (_onset) _recognition.start();
      if (!_onset && _queue.length >= 12) _queue.removeFirst();
    }
    _queue.add(bytes);
    if (++_tick % 3 == 0 && !_speaking) level.value = VoiceAudio.level(bytes);
  }

  void _next(Timer _) {
    if (!_valid) return stop();
    if (_queue.isEmpty) return;
    final pcm = _queue.removeFirst();
    _send({'type': 'audio', 'pcm': base64Encode(pcm)});
  }

  @protected
  void handleAgentLine(String line) {
    if (!_valid) return stop();
    try {
      if (line.length > 524288) throw const FormatException();
      final data = jsonDecode(line) as Data;
      final kind = data['type'] as String;
      final text = data['text'] as String? ?? '';
      if (_pump == null && kind != 'ready' && kind != 'error') return stop('语音连接异常，请再试一次');
      switch (kind) {
        case 'ready':
          final provider = _provider;
          if (_pump != null || provider == null || data['mode'] != 'duplex' || data['provider'] != provider.name) {
            return stop('语音服务已变更，请重新开始');
          }
          stage.value = VoiceStage.listening;
          if (_heard.isEmpty) caption.value = '请说';
          Trial.event('voice', 'connect', trace: _trace, ms: _sessionTime.elapsedMilliseconds);
          _timeout(10, '没有听清，请再试一次');
          _pump = Timer.periodic(const Duration(milliseconds: 20), _next);
        case 'partial':
        case 'final':
          if (text.isEmpty) return;
          _receiving = kind == 'partial';
          stage.value = _receiving ? VoiceStage.listening : VoiceStage.thinking;
          _heard = text;
          if (_receiving) {
            _recognition.start();
          } else {
            _turn++;
            _decisionTime
              ..reset()
              ..start();
            Trial.event(
              'voice',
              'recognize',
              trace: _trace,
              ms: _recognition.isRunning ? _recognition.elapsedMilliseconds : null,
            );
            _recognition
              ..stop()
              ..reset();
            _reply
              ..reset()
              ..start();
          }
          _timeout(_receiving ? 12 : 9);
          final spoken = text.replaceFirst(RegExp(r'^(?:你好[，,\s]*)?(?:(?:通义)?千问|豆包)[，,\s]*(?=请|帮|给|把|找|我要|搜|播|放)'), '');
          caption.value = spoken;
          event(kind, text);
        case 'reply':
          if (_receiving || _localTurn == _turn) return;
          if (text.isNotEmpty) stage.value = VoiceStage.answering;
          if (text.isNotEmpty) _firstReply(1);
          if (text.isNotEmpty) caption.value = assistantCaption(text);
          _timeout(12);
        case 'audio':
          if (_receiving || _localTurn == _turn) return;
          final chunk = base64Decode(data['pcm'] as String);
          if (chunk.isNotEmpty) _firstReply(2);
          stage.value = VoiceStage.answering;
          _speaking = true;
          _talk = true;
          _timeout(15);
          level.value = VoiceAudio.level(chunk);
          final epoch = _drainId;
          unawaited(
            _audio.play(chunk).catchError((Object error) {
              if (!_closed && epoch == _drainId) _failure(error);
            }),
          );
        case 'audio_done':
          if (_receiving || _localTurn == _turn) return;
          unawaited(_drain(++_drainId));
        case 'interrupt':
          if (_reply.isRunning) {
            _reply.stop();
            Trial.event('voice', 'reply', status: 'cancel', trace: _trace, ms: _reply.elapsedMilliseconds);
          }
          _recognition
            ..reset()
            ..start();
          _timeout(12);
          _receiving = true;
          event(kind, '');
          _interrupt();
        case 'tool':
          if (_turn > 0 && data['turn'] == _turn && !_receiving) {
            unawaited(_invoke(data, _turn));
          } else {
            _send({
              'type': 'result',
              'id': data['id'],
              'result': {'status': 'stale'},
            });
          }
        case 'done':
          if (!_speaking && !_receiving) _timeout(_talk ? 8 : 5);
        case 'error':
          final code = data['code'];
          stop(switch (code) {
            'missing-key' => '请在家庭电脑配置语音服务',
            'qwen-budget' || 'duplex-budget' => '本月语音预算已用完，请用键盘搜索',
            'qwen-403' || 'qwen-401' || 'duplex-403' || 'duplex-401' => '请在家庭电脑检查语音服务授权',
            'qwen-empty' || 'duplex-empty' => '没有听清，请再试一次',
            _ => '语音暂不可用，请用键盘搜索',
          });
      }
    } on Object catch (e) {
      _failure(e);
    }
  }

  Future<void> _invoke(Data msg, int turn) async {
    Data result;
    try {
      if ((await voicePair(owner))?['grantRef'] != _api?.grant || !_valid) return stop();
      if (turn != _turn || _receiving) {
        _send({
          'type': 'result',
          'id': msg['id'],
          'result': {'status': 'stale'},
        });
        return;
      }
      result = await tool(msg['name'] as String, msg['args'] as Data);
    } on Object {
      result = {'status': 'failed'};
    }
    _send({
      'type': 'result',
      'id': msg['id'],
      'result': turn == _turn && !_receiving ? result : {'status': 'stale'},
    });
  }

  Future<void> _drain(int id) async {
    try {
      _idle?.cancel();
      await _audio.drain().timeout(const Duration(seconds: 15));
      if (!_valid || id != _drainId) return;
      _speaking = false;
      stage.value = VoiceStage.listening;
      level.value = 0;
      if (!_receiving) {
        _timeout(8);
        if (_pendingSpeech case final value?) {
          _pendingSpeech = null;
          say(value);
        }
      }
    } on Object catch (e) {
      if (!_closed && id == _drainId) _failure(e);
    }
  }

  void _interrupt() {
    _drainId++;
    _speaking = false;
    if (!_closed) {
      stage.value = VoiceStage.listening;
      level.value = 0;
    }
    _pendingSpeech = null;
    unawaited(_audio.interrupt().catchError(_failure));
  }

  void say(String value) {
    if (_pump == null || !_valid || _receiving) return;
    if (_speaking) {
      _pendingSpeech = value;
      return;
    }
    _send({'type': 'speak', 'text': value});
  }

  void stop([String? cause]) {
    if (_closed) return;
    _closed = true;
    final failure = _timedOut ? 'timeout' : 'error';
    final aborted = cause == null ? 'cancel' : failure;
    if (_sessionTime.isRunning && _pump == null) {
      Trial.event('voice', 'connect', trace: _trace, status: aborted, ms: _sessionTime.elapsedMilliseconds);
    }
    if (_recognition.isRunning) {
      Trial.event('voice', 'recognize', trace: _trace, status: aborted, ms: _recognition.elapsedMilliseconds);
    }
    if (_reply.isRunning) {
      Trial.event('voice', 'reply', trace: _trace, status: aborted, ms: _reply.elapsedMilliseconds);
    }
    if (_sessionTime.isRunning || _pump != null) {
      Trial.event(
        'voice',
        'session',
        trace: _trace,
        status:
            cause != null
                ? failure
                : _turn == 0
                ? 'cancel'
                : 'ok',
        ms: _sessionTime.elapsedMilliseconds,
        metrics: {'turns': _turn},
      );
    }
    WidgetsBinding.instance.removeObserver(this);
    _idle?.cancel();
    _limit?.cancel();
    _pump?.cancel();
    _guard?.cancel();
    _queue.clear();
    unawaited(_frames?.cancel().catchError((Object _) {}));
    unawaited(_audio.dispose().catchError((Object _) {}));
    unawaited(_lines?.cancel().catchError((Object _) {}));
    final wire = _socket;
    if (wire != null) {
      // Flush the last verdict before closing, without delaying navigation.
      unawaited(
        wire
            .close()
            .timeout(const Duration(milliseconds: 350))
            .then<void>((_) {}, onError: (Object _) {})
            .whenComplete(wire.destroy),
      );
    }
    _api?.client.close(force: true);
    ended(cause);
    caption.dispose();
    stage.dispose();
    level.dispose();
  }
}

/// Only the voice strip listens to live audio, never the poster grid.
class VoiceStrip extends StatelessWidget {
  const VoiceStrip({super.key, required this.voice, this.selectable = false, this.multiple = false});
  final bool selectable, multiple;
  final VoiceSession voice;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: TvTween(
        begin: 0,
        value: 1,
        duration:
            MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : Duration(milliseconds: voice.screenContext ? 300 : 180),
        builder:
            (_, v, child) => Transform.translate(
              offset: Offset(0, 12 * (1 - v)),
              child: Opacity(opacity: v.clamp(0, 1), child: child),
            ),
        child: DecoratedBox(
          // The global surface already supplies a bottom wash. Avoid a
          // second full-width gradient while the level meter is moving.
          decoration:
              voice.screenContext
                  ? const BoxDecoration()
                  : const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x0010121d), Color(0xf20a0b12), Color(0xff090a11)],
                      stops: [0, .56, 1],
                    ),
                  ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: ValueListenableBuilder(
                    valueListenable: voice.caption,
                    builder:
                        (_, text, _) => SizedBox(
                          width: 710,
                          child: Text(
                            text.characters
                                .takeLast(MediaQuery.textScalerOf(context).scale(19) > 20 ? 52 : 64)
                                .toString(),
                            style: type(
                              19,
                              bold: true,
                            ).copyWith(shadows: const [Shadow(blurRadius: 9), Shadow(blurRadius: 3)]),
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              // Meter updates stay inside the small paint boundary. No live
              // blur over the moving artwork or the changing transcript.
              TvGlass(
                radius: 22,
                tint: const Color(0xd3242632),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: SizedBox(
                  height: 32,
                  child: RepaintBoundary(
                    child: ValueListenableBuilder(
                      valueListenable: voice.stage,
                      builder:
                          (_, stage, _) => TvTween(
                            value: stage.index.toDouble(),
                            duration: const Duration(milliseconds: 200),
                            builder:
                                (_, phase, _) => ValueListenableBuilder(
                                  valueListenable: voice.level,
                                  builder:
                                      (_, level, _) => TvTween(
                                        value: level.isFinite ? level.clamp(0, 1).toDouble() : 0,
                                        duration: const Duration(milliseconds: 108),
                                        builder:
                                            (_, v, _) =>
                                                CustomPaint(size: const Size(134, 32), painter: _Wave(v, phase)),
                                      ),
                                ),
                          ),
                    ),
                  ),
                ),
              ),
              if (selectable || !voice.screenContext) ...[
                const SizedBox(height: 7),
                Text(
                  multiple
                      ? '说第几个，或左右选片 · 返回结束'
                      : selectable
                      ? '确定播放 · 返回结束'
                      : '按返回结束',
                  style: type(12, color: muted),
                ),
              ],
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    ),
  );
}

// No free-running ticker, blur layer, or offscreen buffer. Each live
// amplitude packet only interpolates this small isolated paint surface.
class _Wave extends CustomPainter {
  _Wave(this.value, this.phase);
  final double value, phase;
  static const _cyan = Color(0xff70ddff);
  static const _blue = Color(0xff82a7ff);
  static const _pink = Color(0xffffa5d4);
  static const _white = Color(0xfffaf4ff);
  @override
  void paint(Canvas c, Size size) {
    final voice = value.clamp(0.0, 1.0);
    final speaking = (phase - 2).clamp(0.0, 1.0);
    final thinking = (1 - (phase - 2).abs()).clamp(0.0, 1.0);
    final energy = phase.clamp(0.0, 1.0) * (1 - thinking);
    final amplitude = 1.6 + 2.2 * energy + 8.6 * voice * energy;
    final mid = size.height * .5;
    final bounds = Offset.zero & size;
    final start = Color.lerp(_cyan, _pink, speaking)!;
    final end = Color.lerp(_pink, _cyan, speaking)!;
    final p =
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;
    for (var curve = 0; curve < 3; curve++) {
      final front = curve == 2;
      final tint = front ? 1.0 : .48;
      p
        ..strokeWidth = front ? 2.25 : 1.65
        ..shader = LinearGradient(
          colors: [
            start.withValues(alpha: tint * .28),
            start.withValues(alpha: tint),
            (front ? _white : _blue).withValues(alpha: tint),
            end.withValues(alpha: tint),
            end.withValues(alpha: tint * .28),
          ],
          stops: const [0, .19, .5, .81, 1],
        ).createShader(bounds);
      final path = Path()..moveTo(1, mid);
      for (var i = 1; i <= 54; i++) {
        final t = i / 54;
        final envelope = math.sin(t * math.pi);
        final angle = (t - .5) * (11.5 + voice * energy * 3.5) + phase * 1.5 + curve * 1.8 + voice * energy * 2.3;
        final y = mid + math.sin(angle) * amplitude * envelope * envelope * (front ? 1 : .81);
        path.lineTo(1 + (size.width - 2) * t, y);
      }
      c.drawPath(path, p);
    }
    if (thinking > 0) {
      p
        ..style = PaintingStyle.fill
        ..shader = null
        ..color = _white.withValues(alpha: thinking);
      for (final dx in [-10.0, 0.0, 10.0]) {
        c.drawCircle(Offset(size.width * .5 + dx, mid), 2.3, p);
      }
    }
  }

  @override
  bool shouldRepaint(_Wave old) => old.value != value || old.phase != phase;
}
