enum PlaybackPressure { normal, preflight, unstable }

/// Called once a second while a single decoder owns the stream. Never infer
/// congestion from total device traffic, a first frame, or a seek echo.
final class PlaybackHealth {
  final _delays = <({int second, int burst})>[];
  int _burst = 0, _last = -2;
  bool _probed = false;
  int? _reported;

  int? _previous;
  int _draining = 0, _forecast = -30;

  PlaybackPressure sample(int second, {required bool stalled, required bool observing, int? aheadMs}) {
    final last = _previous;
    _previous = observing && !stalled ? aheadMs : null;
    _draining = last != null && _previous != null && last - _previous! >= 450 ? _draining + 1 : 0;
    // A declining reservoir just warms alternatives. Never interrupt solely
    // on a forecast, especially near credits or on short, fully loaded clips.
    if (_draining >= 3 && _previous! < 9000 && second - _forecast >= 25) {
      _forecast = second;
      return PlaybackPressure.preflight;
    }
    _delays.removeWhere((e) => second - e.second >= 60);
    if (!observing || _delays.isEmpty) {
      _delays.clear();
      _last = -2;
      _probed = false;
      _reported = null;
    }
    if (!observing || !stalled) return PlaybackPressure.normal;
    if (second <= _last) return PlaybackPressure.normal;
    if (second > _last + 1) _burst++;
    _delays.add((second: second, burst: _burst));
    _last = second;
    final count = _burst - _delays.first.burst + 1;
    if ((_reported == null || second - _reported! >= 30) && (count >= 3 || count >= 2 && _delays.length >= 5)) {
      _reported = second;
      _probed = true;
      return PlaybackPressure.unstable;
    }
    if (!_probed && count >= 2) {
      _probed = true;
      return PlaybackPressure.preflight;
    }
    return PlaybackPressure.normal;
  }
}
