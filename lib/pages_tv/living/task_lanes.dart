import 'dart:async';

/// Each background operation owns one in-flight slot. A slow service can only
/// suppress its own next tick. The owner checks its generation after every I/O.
class TaskLanes {
  final _active = <String, Object>{};

  void reset() => _active.clear();

  bool begin(String name, Future<void> Function() run, {void Function()? finished}) {
    if (_active.containsKey(name)) return false;
    final ticket = Object();
    _active[name] = ticket;
    unawaited(() async {
      try {
        await run();
      } on Object {
        // Service-specific instrumentation and retry policy belong to the caller.
      } finally {
        if (identical(_active[name], ticket)) {
          _active.remove(name);
          finished?.call();
        }
      }
    }());
    return true;
  }
}
