part of 'watch_hub.dart';

abstract interface class ViewingSession implements PlaybackSupport {
  void dispose();
}

class _Session extends ChangeNotifier implements ViewingSession, ReserveSupport {
  _Session(this.hub, this.work) : key = viewingKey(work), epoch = hub._epoch;
  final WatchHub hub;
  final Work work;
  late final _short = work.online != null && isShortDrama(work.online!);
  final String key;
  final int epoch;
  int? _want;
  String _playingId = '';
  int _heartbeat = -100, _episode = -1, _depth = 0;
  final _pressure = BufferPressure();
  bool _closed = false, _yielding = false, _watched = false;
  final _ids = <(int, int), String>{};
  Timer? _hide, _leaseTimer;
  late final String _lease = tag(['hold31', DateTime.now().microsecondsSinceEpoch, identityHashCode(this), key]);
  void _protectWork() {
    if (!_active || hub._nas == null) return;
    unawaited(hub._nas!.hold(_lease, cacheWork(hub._scope, work), 90));
    _leaseTimer ??= Timer.periodic(const Duration(seconds: 25), (timer) {
      if (!_alive) {
        timer.cancel();
        _leaseTimer = null;
      } else if (_active) {
        unawaited(hub._nas?.hold(_lease, cacheWork(hub._scope, work), 90));
      }
    });
  }

  String? _text;
  bool get _alive => !_closed && hub._valid(epoch) && hub._session == this;
  bool get _active => _alive && hub._active(epoch);
  void changed() {
    if (_alive) notifyListeners();
  }

  void say(String text) {
    if (!_alive) return;
    _text = text;
    changed();
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 5), () {
      _text = null;
      changed();
    });
  }

  @override
  void dispose() {
    if (_active && _leaseTimer != null) unawaited(hub._nas?.hold(_lease, cacheWork(hub._scope, work), 0));
    _leaseTimer?.cancel();
    _closed = true;
    _hide?.cancel();
    if (hub._session == this) {
      hub._session = null;
      hub._nas?.release();
      hub._edition?.release();
      if (hub._active(epoch)) unawaited(hub._nas?.priority('', 0));
    }
    super.dispose();
  }

  @override
  Future<void> warm() async {
    if (!_alive) return;
    try {
      await hub._ensure();
      if (!_active) return;
      _protectWork();
      unawaited(hub._nas?.priority('', 20));
      // Never wait for a remote listing, a PC poll or a Quark transfer to play.
      if (hub._ready.isEmpty) hub._refreshMedia(epoch, false);
    } on Object {
      /* Online selection continues without a cache. */
    }
  }

  String _id(int episode, int route) =>
      _ids.putIfAbsent((episode, route), () => cacheKey(hub._scope, work, episode, route));

  @override
  QuarkStream? cached(int episode, int route) {
    if (!_active) return null;
    if (hub._edition != null &&
        hub.lib.networkSearch &&
        work.online != null &&
        episode >= 0 &&
        episode < work.online!.episodes.length &&
        route >= 0 &&
        route < work.online!.episodes[episode].routes.length &&
        work.online!.episodes[episode].routes[route].url == LivingLibrary.moonUrl) {
      return hub._edition!.stream(LanCache.publicId, 'file');
    }
    if ((hub._ready.isEmpty && hub._windows.isEmpty) || mediaSlot(work, episode) == null) return null;
    final id = _id(episode, route), kind = hub._ready[id];
    if (kind != null) return hub._nas?.stream(id, kind);
    final window = hub._windows[id], job = hub._media[id];
    if (window == null ||
        job == null ||
        job['drop'] == true ||
        !hub.lib.networkSearch ||
        job['work'] != key ||
        job['manual'] != true && !hub.fragile(work) ||
        preparationRoutes(work.online!.episodes[episode]).any((r) => hub._ready.containsKey(_id(episode, r)))) {
      return null;
    }
    return hub._nas?.window(
      id,
      window.$1,
      window.$2,
      _lease,
      () =>
          _active &&
          hub.lib.networkSearch &&
          hub._media[id]?['drop'] != true &&
          (job['manual'] == true || hub.automatic(work)),
    );
  }

  @override
  String? notice(int episode) => _alive ? _text : null;

  @override
  Future<String> rescue(int episode) => hub.run(work, episode, const WatchRequest(WatchAction.rescue));
  @override
  Future<String> cache(int episode) => hub.run(work, episode, const WatchRequest(WatchAction.cache));

  @override
  void progress(
    int episode,
    int route,
    Duration position,
    Duration total,
    Duration ahead,
    bool starving, {
    bool local = false,
  }) {
    final nas = hub._nas;
    if (!_active || nas == null) return;
    if (_leaseTimer == null) _protectWork();
    if (_episode != episode) {
      _episode = episode;
      _watched = false;
      _depth = 0;
      _heartbeat = -100;
    }
    final low = starving || ahead.inSeconds < 12 && total - position > const Duration(seconds: 12);
    final id = local ? _id(episode, route) : '';
    final changed = _playingId != id;
    if (changed) _watched = false;
    final watched = local && !starving && total.inSeconds > 30 && total - position <= const Duration(seconds: 10);
    if (_now - _heartbeat >= 12 || changed || low != _yielding || watched && !_watched) {
      if (local || changed || low || _yielding || _heartbeat < 0) {
        unawaited(nas.priority(id, low ? 35 : 0, watched: watched && !_watched));
      }
      _playingId = id;
      _yielding = low;
      _heartbeat = _now;
      _watched |= watched;
    }
    if (!local && position.inSeconds >= 3 && _pressure.record(episode, route, starving, _now)) {
      hub.markUnstable(work, episode, route);
    }
    final depth = prefetchDepth(position, total, ahead, starving, unstable: hub.fragile(work), shortDrama: _short);
    if (depth <= _depth || !work.online!.series || !hub.automatic(work)) return;
    _depth = depth;
    unawaited(_next(episode, depth));
  }

  @override
  void considerReserve(int episode, int route) {
    final title = work.online;
    if (!_active ||
        _episode != episode ||
        title == null ||
        !title.series ||
        !hub.automatic(work) ||
        episode < 0 ||
        episode >= title.episodes.length ||
        route < 0 ||
        route >= title.episodes[episode].routes.length) {
      return;
    }
    hub.markUnstable(work, episode, route);
  }

  Future<void> _next(int episode, int depth) async {
    try {
      for (final i in upcoming(work, episode, depth, next: true)) {
        if (!_active || _episode != episode || _yielding) return;
        await hub._queue(work, i, epoch, night: false, manual: false);
      }
      if (_active) hub._schedule(2);
    } on Object {
      /* Let the night planner retry. */
    }
  }

  bool request(int episode) {
    if (!_active) return false;
    if (replacement(episode) == null &&
        !preparationRoutes(work.online!.episodes[episode]).any((r) => cached(episode, r) != null)) {
      return false;
    }
    _want = episode;
    changed();
    return true;
  }

  @override
  bool takeSwitch(int episode) {
    final ok = _want == episode;
    _want = null;
    return ok;
  }

  @override
  ({VodTitle title, int episode, int route})? replacement(int episode) {
    if (!_active) return null;
    final next = hub.lib.resolve(work);
    if (next == null || next.online == null || !CinemaProjection.same(work.online!, next.online!)) return null;
    for (final job in hub._tasks.values) {
      if (job['state'] != 'indexed' || _index(work, job) != episode) continue;
      final i = _index(next, job);
      if (i == null) continue;
      final r = _proofRoute(next.online!, i, job);
      if (r != null) return (title: next.online!, episode: i, route: r);
    }
    return null;
  }

  @override
  Future<void> recordReplacement(VodTitle title, int episode, int route, Duration position, Duration total) async {
    if (_active) await hub.lib.recordCinema(title, episode, route, position, total);
  }
}
