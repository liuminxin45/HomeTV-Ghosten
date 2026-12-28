import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

/// Deliver only to this Dart isolate. No Android input injection, platform
/// back dispatcher, text, voice, volume, home, launches or key repeats.
abstract final class LabInput {
  static const _keys = {
    19: (PhysicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowUp),
    20: (PhysicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowDown),
    21: (PhysicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowLeft),
    22: (PhysicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowRight),
    23: (PhysicalKeyboardKey.select, LogicalKeyboardKey.select),
    4: (PhysicalKeyboardKey.escape, LogicalKeyboardKey.escape),
  };

  static bool press(int code) {
    final key = _keys[code];
    final keyboard = HardwareKeyboard.instance;
    // The pinned Flutter SDK routes FocusManager through keyMessageHandler
    // separately from HardwareKeyboard. Keep this adapter local until that
    // migration finishes. Do not replace the global handler.
    // ignore: deprecated_member_use
    final dispatch = ServicesBinding.instance.keyEventManager.keyMessageHandler;
    if (dispatch == null || key == null || keyboard.physicalKeysPressed.isNotEmpty) return false;
    final stamp = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    void deliver(KeyEvent event) {
      keyboard.handleKeyEvent(event);
      // ignore: deprecated_member_use
      dispatch(KeyMessage([event], null));
    }

    try {
      deliver(KeyDownEvent(physicalKey: key.$1, logicalKey: key.$2, timeStamp: stamp));
    } finally {
      deliver(KeyUpEvent(physicalKey: key.$1, logicalKey: key.$2, timeStamp: stamp));
    }
    return true;
  }
}
