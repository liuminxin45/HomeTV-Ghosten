import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

import 'cinema_quality.dart';
import 'playback_preferences.dart';
import 'quark_api.dart';
import 'quark_index.dart';
import 'vod_library.dart';
import 'vod_quality.dart';
import 'work_identity.dart';

export 'episode_order.dart' show consecutiveEpisodes;

typedef CinemaResolver = Future<QuarkStream> Function(VodRoute route, QuarkTicket ticket);

bool privateRoute(VodRoute route) => route.url.startsWith('private:');

// Route labels can retain an edition even in older catalogues where the
// episode title is only a number. Unknown and explicit cuts cannot be mixed.
String episodeEdition(VodEpisode item, int route) {
  final label = route >= 0 && route < item.routes.length ? item.routes[route].name : '';
  final marker = workEdition('$label \u3000${item.name}').toLowerCase();
  if (marker.startsWith('director') || marker.startsWith('导演')) return 'director';
  if (marker.startsWith('extended') || marker == '加长版') return 'extended';
  if (marker.startsWith('theatrical') || marker == '院线版') return 'theatrical';
  if (marker == 'remastered' || marker == '重制版') return 'remastered';
  if (marker.contains('删减') || marker == 'uncut') return 'uncut';
  return marker;
}

/// A single episode owns a bounded public probe and at most one authorized
/// private request at a time. Only the original route indices leave the plan.
final class CinemaPlan {
  CinemaPlan(
    this.item,
    this.quality,
    this.resolve, {
    required this.valid,
    this.lock,
    this.preferred,
    this.preferences,
    this.probe = VodHttpProbe.new,
    this.preflight = false,
    this.allowBackup,
    this.slowAfter = const Duration(milliseconds: 1500),
    this.trace,
    this.fromStart = false,
    this.leaseTtl = const Duration(seconds: 75),
  }) : _generation = QuarkIndex.changes.value;
  final VodEpisode item;
  final CinemaQuality quality;
  final CinemaResolver resolve;
  final bool Function() valid;
  final int? lock;

  /// Try this eligible route first, then continue normal automatic
  /// failover. Unlike a manual lock it is never a persistent preference.
  final int? preferred;
  final SeasonPlayback? preferences;
  final VodProbe Function() probe;
  final bool preflight, fromStart;
  final bool Function()? allowBackup;
  final Duration slowAfter;
  final _sampledAt = <int, Duration>{};
  bool _warm(int i) =>
      _sampledAt[i] != null &&
      _age.elapsed - _sampledAt[i]! < leaseTtl &&
      _generation == QuarkIndex.changes.value &&
      !_rejected.contains(i);
  bool get hotBackup =>
      active && lock == null && _order.skip(1).any((i) => _eligible(i) && !privateRoute(item.routes[i]) && _warm(i));
  int? _slowSlot;
  bool get changedOnOpen => _slowSlot != null;

  final String? trace;
  late final _edition = episodeEdition(item, item.route);
  bool incompatible = false;
  final Duration leaseTtl;
  final int _generation;
  final _age = Stopwatch()..start();
  final _failed = <int>{};
  final _renewed = <int>{};
  final _triedRenditions = <int, Set<String>>{};
  String? _openedRendition;
  final _rejected = <int>{};
  final _samples = <int, VodSample>{};
  final _watch = Stopwatch();
  final _cancelled = Completer<void>();
  List<int> _order = [];
  VodRace? _race;
  QuarkTicket? _ticket;
  Future<QuarkStream?>? _pending;
  int? _pendingIndex;
  int? _ready;
  int? _reserve;
  VodRace? _checks;
  QuarkStream? _prepared;
  Duration _setup = Duration.zero;
  Duration get setup => _setup;
  bool get stale => _age.elapsed >= leaseTtl || _generation != QuarkIndex.changes.value;
  bool get active => !_cancelled.isCompleted && valid();
  bool get available => _order.isNotEmpty;
  String? failure;
  bool get hasBackup => _order.length > 1;
  int get index => _order.first;
  VodRoute get current => item.routes[index];
  VodSample? get confirmedProbe => available && !privateRoute(current) && _warm(index) ? _samples[index] : null;

  void cancel() {
    if (_cancelled.isCompleted) return;
    _cancelled.complete();
    cancelChecks();
    _race?.cancel();
    _stopPending();
    _prepared = null;
    _ready = null;
  }

  bool _eligible(int i) {
    if (_failed.contains(i) || i < 0 || i >= item.routes.length) return false;
    final otherEdition = episodeEdition(item, i) != _edition;
    if (lock == null && otherEdition) return false;
    if (!fromStart && item.resume > Duration.zero && (otherEdition || quality.incompatible(item, item.routes[i]))) {
      incompatible = true;
      return false;
    }
    return true;
  }

  // Spread the small probe budget across independent origins before mirrors.
  // Retain every slot: two paths on a CDN need not be the same media.
  List<int> _diverse(Iterable<int> input, {String? avoid}) {
    final seen = <String>{if (avoid != null) avoid};
    final first = <int>[], later = <int>[];
    for (final i in input) {
      final route = item.routes[i];
      if (privateRoute(route) || quality.cooling(route) && _order.any((s) => !quality.cooling(item.routes[s]))) {
        continue;
      }
      (seen.add(CinemaQuality.network(route)) ? first : later).add(i);
    }
    return [...first, ...later];
  }

  void _rank() {
    incompatible = false;
    _order =
        lock == null
            ? quality
                .order(item, samples: _samples, inconclusive: _rejected, preferences: preferences)
                .where(_eligible)
                .toList()
            : [if (_eligible(lock!)) lock!];
  }

  /// Select a complete, verified LAN copy of an eligible original slot.
  /// Selection does not promote the CDN or grant a different account access.
  QuarkStream? selectCache(QuarkStream? Function(int slot) cached) {
    if (!active || preferred != null) return null;
    if (!available) _rank();
    for (final i in _order) {
      final stream = cached(i);
      if (stream == null) continue;
      _race?.cancel();
      _stopPending();
      _order.remove(i);
      _order.insert(0, i);
      return stream;
    }
    return null;
  }

  /// A slow but still advancing stream may be the only playable copy.
  /// Retain one rollback slot only for proactive recovery. Hard failures
  /// and manual changes never make their failing source a fallback.
  void reserveCurrent() {
    if (active && lock == null && hasBackup) _reserve = index;
  }

  bool restoreReserve() {
    final slot = _reserve;
    _reserve = null;
    if (!active || slot == null || !_failed.remove(slot)) return false;
    if (!_eligible(slot)) {
      _failed.add(slot);
      return false;
    }
    _stopPending();
    _order.insert(0, slot);
    return true;
  }

  void cancelChecks() {
    _checks?.cancel();
    _checks = null;
  }

  /// A tiny, bounded race between alternate public routes while the current
  /// decoder continues. Never probe a private lease or reorder under playback.
  Future<void> checkBackups() async {
    if (!active || lock != null || !hasBackup) return;
    final before = index;
    final others = _diverse(_order.skip(1), avoid: CinemaQuality.network(current));
    if (others.isEmpty) return;
    _race?.cancel();
    bool live() => active && available && index == before;
    final race =
        _race = VodRace(
          quality: VodQuality(),
          createProbe: probe,
          budget: const Duration(milliseconds: 850),
          valid: live,
          parallelism: 1,
          limit: 2,
          onInconclusive: _rejected.add,
          onSample: (i, sample) {
            if (!live()) return;
            _samples[i] = sample;
            _sampledAt[i] = _age.elapsed;
            _rejected.remove(i);
          },
        );
    _checks = race;
    await race.order(item.routes, others);
    if (_checks == race) {
      _checks = null;
      if (live()) {
        // Retain the actual decoder at index zero while warming a backup.
        _rank();
        if (_order.remove(before)) _order.insert(0, before);
      }
    }
  }

  Future<void> prepare() async {
    if (!active) return;
    _rank();
    if (!available) return;
    final requested = preferred;
    if (requested != null && lock == null && !preflight && _order.remove(requested)) {
      _order.insert(0, requested);
      return;
    }
    final public = _diverse(_order);
    // Reuse verified success to shorten the race for a proven primary.
    // Repeated congestion still merits the full probe budget.
    final proven = quality.reliable(current) && !quality.needsReserve(current);
    if (lock == null && public.isNotEmpty && (_order.length > 1 || preflight)) {
      // The TVBox prober is completely separate from private URL leases.
      final race =
          _race = VodRace(
            quality: VodQuality(),
            createProbe: probe,
            budget: Duration(
              milliseconds:
                  preflight
                      ? 1600
                      : proven
                      ? 360
                      : 1000,
            ),
            valid: () => active,
            parallelism: privateRoute(current) ? 1 : 2,
            limit: preflight ? 4 : 6,
            onInconclusive: _rejected.add,
            onSample: (i, sample) {
              if (active) {
                _samples[i] = sample;
                _sampledAt[i] = _age.elapsed;
              }
            },
          );
      if (public.any((i) => race.quality.canProbe(item.routes[i]))) {
        if (privateRoute(current)) _beginPrivate(index);
        await race.order(item.routes, public);
        if (!active) return;
        _rank();
        if (available && _pendingIndex != index) _stopPending();
      }
    }
    if (preflight && active && available && privateRoute(current)) {
      final indexBefore = index;
      final source = await _private(indexBefore);
      if (!active) return;
      if (source != null) {
        _prepared = source;
        _ready = indexBefore;
      } else if (hasBackup) {
        // A missed preflight is not a playback failure. Retain it as a fallback.
        _order.add(_order.removeAt(0));
      }
    }
  }

  Completer<void>? _abandon;
  void _stopPending() {
    _ticket?.cancel();
    _ticket = null;
    _abandon?.complete();
    _abandon = null;
    _pending = null;
    _pendingIndex = null;
  }

  void _beginPrivate(int i) {
    if (_pending != null && _pendingIndex == i) return;
    _stopPending();
    final ticket = QuarkTicket(
      playback: QuarkPlayback(
        trace: trace,
        seek: !fromStart && item.resume > Duration.zero,
        exclude: Set<String>.unmodifiable(_triedRenditions[i] ?? const <String>{}),
      ),
    );
    final abandoned = _abandon = Completer<void>();
    _ticket = ticket;
    _pendingIndex = i;
    _watch
      ..reset()
      ..start();
    final timeout = Duration(
      seconds:
          preflight
              ? 4
              : hasBackup
              ? 5
              : 10,
    );
    _pending = Future.any<QuarkStream?>([
      Future.sync(() => resolve(item.routes[i], ticket))
          .then<QuarkStream?>((stream) {
            if (!active || ticket.cancelled || ticket != _ticket) return null;
            final elapsed = _watch.elapsedMilliseconds;
            _watch.stop();
            if (item.routes[i].url.startsWith('private:q.')) {
              _samples[i] = VodSample(elapsed, elapsed);
            }
            return stream;
          })
          .catchError((Object error) {
            if (!active || ticket.cancelled || ticket != _ticket) return null;
            final reason =
                error is QuarkFailure
                    ? error.expired
                        ? 'account'
                        : error.unavailable
                        ? 'unavailable'
                        : 'stream'
                    : error is StateError
                    ? 'catalog'
                    : 'resolve';
            failure = switch (reason) {
              'account' => '登录已过期，请在“管理片库”中重新授权',
              'unavailable' => '当前影片不可用',
              'stream' => '暂未获取到可播放版本',
              _ => '暂时无法播放',
            };
            debugPrint('LivingMedia resolve reason=$reason elapsed=${_watch.elapsedMilliseconds}ms');
            return null;
          }),
      abandoned.future.then<QuarkStream?>((_) => null),
    ]).timeout(
      timeout,
      onTimeout: () {
        if (active && ticket == _ticket) {
          failure = '连接超时';
          debugPrint('LivingMedia resolve reason=timeout');
        }
        ticket.cancel();
        return null;
      },
    );
  }

  Future<QuarkStream?> _private(int i) async {
    _beginPrivate(i);
    final pending = _pending!;
    Timer? deadline;
    // Reuse an already verified media prefix. No new private lease or decoder.
    // Keep the original available for recovery, without penalising slow DNS
    // or writing a quality failure before playback starts.
    if (!preflight && hasBackup && lock == null && preferred == null && !_hedged.contains(i)) {
      final race = Completer<QuarkStream?>();
      deadline = Timer(slowAfter - _watch.elapsed, () {
        if (!active ||
            !available ||
            index != i ||
            !identical(pending, _pending) ||
            !(allowBackup?.call() ?? true) ||
            !hotBackup ||
            race.isCompleted) {
          return;
        }
        final backup = _order
            .skip(1)
            .firstWhere((slot) => _eligible(slot) && !privateRoute(item.routes[slot]) && _warm(slot));
        _hedged.add(i);
        _slowSlot = i;
        _order
          ..remove(backup)
          ..insert(0, backup);
        race.complete(null);
        _stopPending();
      });
      try {
        final result = await Future.any([pending, race.future]);
        if (active && _slowSlot == i && available && index != i) return _publicStream();
        if (!active || _pendingIndex != i) {
          if (!active) _stopPending();
          return null;
        }
        _finishPrivate();
        return result;
      } finally {
        deadline.cancel();
      }
    }
    final stream = await pending;
    if (!active || _pendingIndex != i) {
      if (!active) _stopPending();
      return null;
    }
    _finishPrivate();
    return stream;
  }

  final _hedged = <int>{};

  void _finishPrivate() {
    _watch.stop();
    _setup = _watch.elapsed;
    _pending = null;
    _pendingIndex = null;
  }

  QuarkStream _publicStream() {
    _setup = Duration.zero;
    final url = current.url;
    return QuarkStream(
      url,
      Uri.tryParse(url)?.host == 'upload.wikimedia.org'
          ? const {
            'User-Agent': 'GhostenLiving/1.5 (https://github.com/GhostenEditor/Ghosten-Player; personal home cinema)',
          }
          : const {},
    );
  }

  Future<QuarkStream?> open() async {
    _openedRendition = null;
    _slowSlot = null;
    if (!active || !available) return null;
    if (!privateRoute(current)) {
      _stopPending();
      return _publicStream();
    }
    if (_ready == index && !stale) {
      final stream = _prepared;
      _prepared = null;
      _ready = null;
      _openedRendition = stream?.rendition;
      return stream;
    }
    _prepared = null;
    _ready = null;
    final slot = index;
    final stream = await _private(slot);
    if (active && available && slot == index) _openedRendition = stream?.rendition;
    return stream;
  }

  /// An expired lease can be renewed once. Eligible Quark files can also
  /// switch rendition without changing the selected edition or account.
  bool advance({
    bool refresh = false,
    bool transient = false,
    bool incompatible = false,
    bool unsupported = false,
    bool stalled = false,
  }) {
    if (!active || !available) return false;
    _race?.cancel();
    final i = index;
    final rendition = _openedRendition;
    _openedRendition = null;
    // A denied/expired URL gets one fresh signature. Other playback failures
    // should not be handed the same original on every retry. Recovery stays
    // inside this account, file, episode, edition and manual route lock.
    if (!incompatible && !unsupported && refresh && privateRoute(current) && _renewed.add(i)) return true;
    if (!incompatible && rendition != null && privateRoute(current)) {
      final failed = _triedRenditions.putIfAbsent(i, () => <String>{});
      // One alternate per slot when there are other versions. For a single
      // file allow one further step down. The player keeps its 25 s budget.
      final limit = hasBackup ? 1 : 2;
      if (failed.length < limit && failed.add(rendition)) {
        // Do not return to the original if it already failed probing.
        if (rendition != 'original') failed.add('original');
        return true;
      }
    } else if (!incompatible && !unsupported && transient && !hasBackup && _renewed.add(i)) {
      return true;
    }
    if (incompatible) {
      quality.differentCut(item, current);
    } else {
      quality.failure(current, unsupported: unsupported, stalled: stalled);
    }
    _failed.add(i);
    final failedOrigin = stalled && !privateRoute(current) ? CinemaQuality.network(current) : null;
    _rank();
    if (failedOrigin != null && _order.length > 1) {
      final next = _order.indexWhere((r) => CinemaQuality.network(item.routes[r]) != failedOrigin);
      if (next > 0) _order.insert(0, _order.removeAt(next));
    }
    return available;
  }
}
