import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Android owns the server address, credentials, APK verification and installation.
/// Never send a URL or a download path from an app route.
class LanUpdate {
  const LanUpdate._(this._data);

  static const _channel = MethodChannel('local.hometv/updates');
  final Map<String, Object?> _data;

  bool get enabled => _data['enabled'] == true;
  bool get supported => _data['supported'] == true;
  bool get busy => _data['busy'] == true || _data['state'] == 'SUBMITTED';
  bool get available => _data['available'] == true;
  bool get needsConfirmation => _data['state'] == 'CONFIRM' || _data['state'] == 'FAILED';
  String get version => _data['versionName'] as String? ?? '';
  String get code => _data['versionCode']?.toString() ?? '';
  String get message => _data['message'] as String? ?? '';
  String get server => (_data['server'] as String? ?? '').replaceFirst('http://', '');

  static Future<LanUpdate> _call(String method, [Map<String, bool>? args]) async {
    try {
      final data = await _channel.invokeMapMethod<String, Object?>(method, args);
      if (data != null) return LanUpdate._(data);
    } on PlatformException {
      // Avoid exposing installer diagnostics or file paths on the shared screen.
    } on MissingPluginException {
      // The TV updater is only bundled in the Android application.
    }
    return const LanUpdate._({'message': '更新服务暂不可用，请重新打开 Ghosten Player'});
  }

  static Future<LanUpdate> status() => _call('status');
  static Future<LanUpdate> check({required bool automatic}) => _call('check', {'automatic': automatic});
  static Future<LanUpdate> install({required bool manual}) => _call('install', {'manual': manual});
  static Future<LanUpdate> setEnabled(bool enabled) => _call('setEnabled', {'enabled': enabled});
  static Future<void> cancel({bool manual = false}) async {
    await _call('cancel', manual ? {'manual': true} : null);
  }
}

/// Wrap only the home route. Players, detail pages and dialogs cover it,
/// and Ghosten's settings drawer creates a local history entry on that route.
class LanUpdateGuard extends StatefulWidget {
  const LanUpdateGuard({super.key, required this.child});
  final Widget child;

  @override
  State<LanUpdateGuard> createState() => _LanUpdateGuardState();
}

class _LanUpdateGuardState extends State<LanUpdateGuard> with WidgetsBindingObserver {
  static const _idle = Duration(seconds: 20);
  static const _interval = Duration(minutes: 5);
  final _clock = Stopwatch()..start();
  Duration _nextCheck = Duration.zero;
  Timer? _timer;
  int _generation = 0;
  bool _automatic = false;
  bool _visible = false;

  bool get _active => _visible && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    final visible = route != null && route.isCurrent && !route.canPop;
    if (_visible != visible) {
      _visible = visible;
      _reset();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _reset();

  bool _onKey(KeyEvent event) {
    if (_visible) _reset();
    return false; // Let Ghosten handle every key, including long presses.
  }

  void _reset() {
    _generation++;
    _timer?.cancel();
    if (_automatic) {
      _automatic = false;
      _nextCheck = Duration.zero;
      unawaited(LanUpdate.cancel());
    }
    if (_active) {
      final remaining = _nextCheck - _clock.elapsed;
      _timer = Timer(remaining > _idle ? remaining : _idle, _poll);
    }
  }

  Future<void> _poll() async {
    final generation = _generation;
    final status = await LanUpdate.status();
    if (generation != _generation || !_active || !status.enabled || !status.supported) return;
    if (!status.busy) {
      _automatic = true;
      _nextCheck = _clock.elapsed + _interval;
      await LanUpdate.check(automatic: true);
      if (generation != _generation) return;
      _automatic = false;
    }
    _reset();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _visible = false;
    _reset();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _reset(),
      onPointerMove: (_) => _reset(),
      onPointerSignal: (_) => _reset(),
      child: widget.child,
    );
  }
}
