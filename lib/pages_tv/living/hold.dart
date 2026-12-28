import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// One selection per physical press, even on remotes that send repeat events.
/// Cancel on focus loss so a newly opened route cannot inherit a pending tap.
final class RemoteHold with WidgetsBindingObserver {
  static const _accept = [
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
  ];
  static bool accepts(LogicalKeyboardKey key) => _accept.contains(key);
  Timer? _timer;
  LogicalKeyboardKey? _key;

  Object? _target;
  FocusNode? _owner;

  void _focusChanged() {
    if (_owner != FocusManager.instance.primaryFocus) cancel();
  }

  // Android synthesizes missing key releases on focus changes. A release
  // is only an activation while the original user press is still owned.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) cancel();
  }

  void cancel() {
    if (_key != null) {
      WidgetsBinding.instance.removeObserver(this);
      FocusManager.instance.removeListener(_focusChanged);
    }
    _owner = null;
    _target = null;
    _timer?.cancel();
    _timer = null;
    _key = null;
  }

  bool handle(KeyEvent event, {Object? target, required VoidCallback onTap, required VoidCallback onHold}) {
    if (!_accept.contains(event.logicalKey)) {
      if (event is! KeyUpEvent) cancel();
      return false;
    }
    if (event.synthesized || (event is KeyDownEvent && _key != null && _key != event.logicalKey)) {
      cancel();
      return true;
    }
    if (event is KeyDownEvent && _key == null) {
      _target = target;
      _key = event.logicalKey;
      _owner = FocusManager.instance.primaryFocus;
      FocusManager.instance.addListener(_focusChanged);
      WidgetsBinding.instance.addObserver(this);
      _timer = Timer(const Duration(milliseconds: 520), () {
        cancel();
        onHold();
      });
    } else if (event is KeyUpEvent && event.logicalKey == _key) {
      final short = _timer != null && target == _target;
      cancel();
      if (short) onTap();
    }
    return true;
  }
}
