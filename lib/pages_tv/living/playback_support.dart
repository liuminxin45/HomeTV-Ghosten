import 'package:flutter/foundation.dart';

import 'quark_api.dart';
import 'vod_library.dart';

/// DUMP diagnostics use only an isolated public test fixture.
abstract interface class PlaybackSample {
  void started(bool local, Duration elapsed, Duration start);
}

abstract interface class ReserveSupport {
  void considerReserve(int episode, int route);
}

/// One instance per cinema route, always scoped to the original episode slots.
/// Calls never grant permission to a different member or an adjacent episode.
abstract interface class PlaybackSupport implements Listenable {
  Future<void> warm();
  QuarkStream? cached(int episode, int route);
  String? notice(int episode);
  Future<String> rescue(int episode);
  Future<String> cache(int episode);

  /// [local] reports the actual decoder input, not cache availability.
  void progress(
    int episode,
    int route,
    Duration position,
    Duration total,
    Duration ahead,
    bool starving, {
    bool local = false,
  });

  /// Newly verified alternative from the current catalogue. Revalidate the
  /// work/edition/slot here; the player independently guards the handoff.
  ({VodTitle title, int episode, int route})? replacement(int episode);
  Future<void> recordReplacement(VodTitle title, int episode, int route, Duration position, Duration total);

  /// Atomically consume a user request, e.g. "切到准备好的版本".
  bool takeSwitch(int episode);
}
