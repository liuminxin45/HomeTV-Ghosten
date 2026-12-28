import 'vod_library.dart';
import 'vod_quality.dart';

/// A finite plan per episode. The candidate is kept separate from the member's
/// preference until Media3 reports progress, even for a resumed title.
class VodRetry {
  VodRetry(this.episode, {VodRace? race}) : _race = race ?? VodRace() {
    final seen = <String>{};
    for (var i = 0; i < episode.routes.length; i++) {
      final index = (episode.route + i) % episode.routes.length;
      if (seen.add(episode.routes[index].url)) _order.add(index);
      if (episode.pinned) break;
    }
  }

  final VodEpisode episode;
  final VodRace _race;
  final _order = <int>[];
  int _cursor = 0;
  bool _retried = false;
  int? _startup;
  bool _confirmed = false;
  bool _cancelled = false;

  bool get needsProbe =>
      !episode.pinned && _order.length > 1 && _order.any((index) => _race.quality.canProbe(episode.routes[index]));

  Future<void> prepare() async {
    if (!needsProbe || _cancelled) return;
    final result = await _race.order(episode.routes, _order);
    if (_cancelled || switched || _retried || _confirmed) return;
    _order
      ..clear()
      ..addAll(result);
  }

  void cancel() {
    _cancelled = true;
    _race.cancel();
  }

  void started(Duration time) {
    _startup ??= time.inMilliseconds;
  }

  int get index => _order[_cursor];
  VodRoute get current => episode.routes[index];
  bool get canSwitch => _cursor + 1 < _order.length;
  bool get switched => _cursor > 0;
  bool get retried => _retried;

  // Prefer a different line over waiting for another timeout. If there is
  // only one candidate, transient failures get exactly one same-line retry.
  bool advance({required bool transient}) {
    _race.quality.failed(current);
    _startup = null;
    _confirmed = false;
    if (canSwitch) {
      _cursor++;
      return true;
    }
    if (!transient || _order.length != 1 || _retried) return false;
    _retried = true;
    return true;
  }

  void confirm() {
    if (!_confirmed) _race.quality.played(current, _startup);
    _confirmed = true;
    if (!episode.pinned) episode.route = index;
  }
}
