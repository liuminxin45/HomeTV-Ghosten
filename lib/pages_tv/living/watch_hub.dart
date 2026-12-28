import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute, debugPrintSynchronously, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'agent_client.dart';
import 'cinema_catalog.dart';
import 'cinema_plan.dart';
import 'cinema_player.dart';
import 'lan_cache.dart';
import 'library.dart';
import 'motion.dart';
import 'naming_index.dart';
import 'playback_support.dart';
import 'public_releases.dart';
import 'quark_api.dart';
import 'quark_index.dart';
import 'release_visuals.dart';
import 'series_images.dart';
import 'short_drama.dart';
import 'task_lanes.dart';
import 'trial.dart';
import 'vod_library.dart';
import 'vod_quality.dart';
import 'voice_intent.dart';
import 'voice_session.dart';
import 'watch_intent.dart';
import 'weekly.dart';
import 'work_identity.dart' show catalogWorkTitle, cleanWorkTitle;

part 'discovery.dart';
part 'discovery_ranking.dart';
part 'watch_cache.dart';
part 'watch_probe.dart';
part 'watch_support.dart';
part 'watch_tasks.dart';
part 'watch_voice.dart';

const _vault = MethodChannel('living/vault');
int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// One coordinator per application. Vault records are scoped to BOTH the
/// enrolled grant and the current TV member. No provider links in the journal.
class WatchHub {
  WatchHub._(this.lib) : _connect = AgentTransport.new;
  @visibleForTesting
  WatchHub.forTest(this.lib, this._connect);
  final AgentTransport Function(Data pair) _connect;
  static final _instances = Expando<WatchHub>();
  static WatchHub of(LivingLibrary lib) => _instances[lib] ??= WatchHub._(lib);
  final LivingLibrary lib;
  late final VoiceSaves voiceSaves = VoiceSaves(this);
  final _lanes = TaskLanes();
  late final Discovery discovery = Discovery(this);
  final banner = ValueNotifier<String?>(null);
  String _owner = '', _scope = '';
  bool _alive = false, _busy = false;
  int _epoch = 0, _profileAt = 0, _plannedAt = 0;
  Data? _pair;
  Future<void>? _boot;
  Future<void> _writes = Future.value();
  Timer? _tick, _hide, _planning;
  LanCache? _nas;
  LanCache? _edition;
  Future<bool> _bindEdition(int epoch, bool Function() current) async {
    if (!current() || !await _paired(epoch) || !current()) return false;
    final agent = AgentTransport(_pair!);
    final relay = LanCache.openEdition(agent.name, agent.port, agent.grant, agent.client);
    try {
      final caps = await agent.capabilities();
      if (!current() ||
          !_active(epoch) ||
          caps['grantRef'] != agent.grant ||
          caps['explore34'] != true ||
          !await relay.verifyEdition()) {
        return false;
      }
      await relay.bind();
      if (!current() || !_active(epoch)) return false;
      if (_edition != null && _session != null) return true;
      _edition?.dispose();
      _edition = relay;
      return true;
    } finally {
      if (!identical(relay, _edition)) relay.dispose();
    }
  }

  _Session? _session;
  final _tasks = <String, Data>{}, _media = <String, Data>{}, _auto = <String, bool>{};
  // Correlation lives only as long as this in-memory row. Never persist
  // identifiers, URLs, titles or device timing state in either journal.
  final _trialJobs = Expando<TrialSpan>();
  final _pending = <String>{};
  final _cacheMissUntil = <String, int>{};
  int _lastUpgrade = -600;
  final _queueRevision = <String, int>{};
  final _ready = <String, String>{};
  final _windows = <String, (String, String)>{};
  bool _valid(int e) => _alive && _epoch == e && !lib.kids && _owner == lib.member;
  bool _active(int e) => _valid(e) && _pair != null;
  void mount() {
    if (_alive) return;
    _alive = true;
    lib.addListener(_changed);
    _changed();
  }

  void _reset() {
    discovery.close();
    _epoch++;
    _pair = null;
    _scope = '';
    _boot = null;
    _busy = false;
    _lanes.reset();
    _profileAt = _plannedAt = 0;
    _nas?.dispose();
    _nas = null;
    _edition?.dispose();
    _edition = null;
    _tick?.cancel();
    _hide?.cancel();
    _planning?.cancel();
    _tasks.clear();
    _media.clear();
    _auto.clear();
    _pending.clear();
    _cacheMissUntil.clear();
    _unstable.clear();
    _queueRevision.clear();
    _lastUpgrade = -600;
    _ready.clear();
    _windows.clear();
    policyVersion++;
    banner.value = null;
    lib.prepared.clear();
  }

  void unmount() {
    _alive = false;
    lib.removeListener(_changed);
    _reset();
    _owner = '';
  }

  // Grant precision: auto-download and auto-transfer are independent.
  bool cloudEnabled(Work work) =>
      lib.following(work) && !lib.hidden(work) && (_auto['pan:${viewingKey(work)}'] ?? false);

  int policyVersion = 0;
  bool fillsSeason(Work w, int season) =>
      _active(_epoch) && lib.following(w) && !lib.hidden(w) && (_auto['season:${viewingKey(w)}:$season'] ?? false);
  bool _optimize(Work w) => lib.following(w) && !lib.hidden(w) && (_auto['better:${viewingKey(w)}'] ?? false);
  bool preparingSlot(Work w, int season, int episode) =>
      _pending.contains(tag([viewingKey(w), season, episode, true])) ||
      _tasks.values.any(
        (j) =>
            j['work'] == viewingKey(w) &&
            j['season'] == season &&
            j['episode'] == episode &&
            j['save'] == true &&
            const {
              'pending',
              'ambiguous',
              'saved',
              'saved_unverified',
              'indexed',
              'no_space',
              'account_unavailable',
            }.contains(j['state']),
      );

  bool _allowedJob(Data row) {
    if (row['voice'] == true) {
      return lib.networkSearch &&
          row['save'] == true &&
          row['destination'] is String &&
          (row['destination'] as String).isNotEmpty;
    }
    if (row['better'] == true) {
      return lib.networkSearch &&
          lib.agentWorks.any(
            (w) =>
                viewingKey(w) == row['work'] &&
                _optimize(w) &&
                _index(w, row) != null &&
                !w.online!.episodes[_index(w, row)!].pinned,
          );
    }
    if (row['upgrade'] != true) return true;
    if (!lib.networkSearch || _auto['pan:${row['work']}'] != true) return false;
    for (final work in lib.agentWorks) {
      if (viewingKey(work) != row['work'] || !cloudEnabled(work)) continue;
      final i = _index(work, row);
      if (i == null) return false;
      final ep = work.online!.episodes[i];
      return !ep.pinned &&
          !ep.watched &&
          episodeEdition(ep, ep.route) == row['edition'] &&
          !ep.routes.any((r) => r.url.startsWith('private:q.'));
    }
    return false;
  }

  void _changed() {
    if (_owner != lib.member) {
      _reset();
      _owner = lib.member;
      if (!lib.kids && !const bool.fromEnvironment('FLUTTER_TEST')) unawaited(discovery.load());
    }
    if (!_active(_epoch)) return;
    if (_auto.isNotEmpty) {
      final revoked = <String>{};
      for (final work in lib.agentWorks) {
        if (!lib.following(work) || lib.hidden(work)) {
          final id = viewingKey(work);
          revoked.addAll(['pan:$id', 'better:$id', ..._auto.keys.where((k) => k.startsWith('season:$id:'))]);
        }
      }
      final before = _auto.length;
      _auto.removeWhere((key, _) => revoked.contains(key));
      if (_auto.length != before) {
        policyVersion++;
        unawaited(_save());
      }
    }
    if (!lib.networkSearch) {
      for (final job in _tasks.values) {
        if (job['state'] == 'pending') job['state'] = 'cancel';
      }
      unawaited(_save());
      _schedule(1);
    }
    _planning?.cancel();
    _planning = Timer(const Duration(seconds: 3), () {
      if (_session == null) unawaited(refresh());
    });
  }

  void feedback(String text) {
    if (!_alive || lib.kids) return;
    if (_pair != null) {
      _say(text);
      return;
    }
    banner.value = text;
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () => banner.value = null);
  }

  void _say(String text, {String? key}) {
    if (!_active(_epoch)) return;
    final playing = _session;
    if (playing != null) {
      if (key == null || key == playing.key) playing.say(text);
      return;
    }
    banner.value = text;
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () => banner.value = null);
  }

  void _schedule([int? delay]) {
    _tick?.cancel();
    if (!_active(_epoch)) return;
    final pending = _tasks.values.any((v) => v['state'] == 'pending' || v['state'] == 'cancel');
    final jobs = _media.values.any((v) => _running(v['state']));
    _tick = Timer(
      Duration(
        seconds:
            delay ??
            (pending
                ? 4
                : jobs
                ? 16
                : 90),
      ),
      () => unawaited(refresh()),
    );
  }

  Future<void> _save() async {
    if (!_active(_epoch)) return;
    final key = 'viewing.$_scope';
    _unstable.removeWhere((_, until) => until <= _now);
    final raw = jsonEncode({'tasks': _tasks, 'media': _media, 'auto': _auto, 'unstable': _unstable});
    _writes = _writes
        .then((_) => _vault.invokeMethod<void>('write', {'key': key, 'value': raw}))
        .catchError((Object _) {});
    await _writes;
  }

  Future<bool> _paired(int epoch) async {
    if (!_active(epoch)) return false;
    final pair = await voicePair(_owner);
    if (!_active(epoch)) return false;
    if (pair?['grantRef'] != _pair!['grantRef']) {
      _reset();
      return false;
    }
    return true;
  }

  Future<void> _init(int e) async {
    try {
      final pair = await voicePair(_owner);
      if (pair == null || !_valid(e)) return;
      final scope = tag([_owner, pair['grantRef']]);
      await _writes;
      final raw = await _vault.invokeMethod<String>('read', 'viewing.$scope');
      final config = await _vault.invokeMethod<String>('read', 'media.$scope');
      if (!_valid(e)) return;
      if (raw != null) {
        final state = jsonDecode(raw) as Data;
        _tasks.addAll((state['tasks'] as Data).cast<String, Data>());
        _media.addAll((state['media'] as Data).cast<String, Data>());
        _auto.addAll((state['auto'] as Data).cast<String, bool>());
        if (state['unstable'] case final Data recent) {
          for (final entry in recent.entries.take(100)) {
            final until = entry.value;
            if (until is int && until > _now && until <= _now + 43200) _unstable[entry.key] = until;
          }
        }
      }
      _scope = scope;
      _pair = pair;
      if (config != null) await _install(jsonDecode(config) as Data, e);
    } on Object {
      /* Local playback never depends on a reachable agent. */
    } finally {
      if (_epoch == e) _boot = null;
    }
  }

  Future<void> _install(Data config, int e) async {
    if (!_active(e)) return;
    final next = LanCache(config);
    try {
      await next.bind();
      if (!_active(e) || _nas != null && _session != null) {
        next.dispose();
        return;
      }
      _nas?.dispose();
      _nas = next;
    } on Object {
      next.dispose();
      rethrow;
    }
  }

  Future<void> _ensure() async {
    if (!_alive) mount();
    if (lib.kids) return;
    if (_pair == null) {
      await (_boot ??= _init(_epoch));
    }
  }

  Future<T> _pc<T>(int e, Future<T> Function(AgentTransport, Data) fn) async {
    if (!await _paired(e)) throw const FormatException();
    final api = _connect(_pair!);
    try {
      final caps = await api.capabilities();
      if (!_active(e) || caps['grantRef'] != api.grant) throw const FormatException();
      return await fn(api, caps);
    } finally {
      api.client.close(force: true);
    }
  }

  Future<void> _profile(int e) async {
    try {
      _profileAt = _now;
      final config = await _pc(e, (api, _) => api.call('GET', 'cache/profile'));
      if (!_active(e)) return;
      await _install(config, e);
      if (_active(e)) await _vault.invokeMethod<void>('write', {'key': 'media.$_scope', 'value': jsonEncode(config)});
    } on Object {
      /* The paired PC can be asleep. Keep the last pinned endpoint. */
    }
  }

  Future<void> refresh({bool plan = false}) async {
    if (!_alive || lib.kids || _busy) return;
    final e = _epoch;
    _busy = true;
    try {
      await _ensure();
      if (!await _paired(e)) return;
      final needsProfile = _profileAt == 0 || _now - _profileAt > (_nas == null ? 90 : 3600);
      if (needsProfile) {
        _lanes.begin(
          'profile',
          () => _profile(e),
          finished: () {
            if (_active(e) && _nas != null) _schedule(1);
          },
        );
      }
      _refreshMedia(e, plan);
      _lanes.begin('rescue', () async {
        await _poll(e);
        if (_active(e)) _publish();
        if (_active(e) && lib.networkSearch) await _prepareNext(e);
      });
    } on Object {
      /* Retry on next bounded tick. */
    } finally {
      if (_epoch == e) {
        _busy = false;
        _schedule();
      }
    }
  }

  void _refreshMedia(int e, bool plan) {
    if (!_active(e) || _nas == null) return;
    _lanes.begin(
      'media',
      () => _syncCache(e, plan),
      finished: () {
        if (_active(e)) _publish();
      },
    );
  }

  void _publish() {
    final next = <String>{};
    final readyKeys = <String>{
      for (final job in _media.values)
        if (job['manual'] == true && job['state'] == 'ready') job['work'] as String,
      for (final job in _tasks.values)
        if (job['state'] == 'indexed' && job['proof'] != null) job['work'] as String,
    };
    if (readyKeys.isNotEmpty) {
      for (final work in lib.agentWorks) {
        final key = viewingKey(work);
        if (!readyKeys.contains(key)) continue;
        final t = work.online!;
        for (final j in [..._media.values, ..._tasks.values]) {
          if (j['work'] != key || j['manual'] == false) continue;
          final index = _index(work, j);
          if (index == null || t.episodes[index].watched) continue;
          if (j['state'] == 'ready' &&
                  _ready.containsKey(j['id']) &&
                  preparationRoutes(t.episodes[index]).any((r) => cacheKey(_scope, work, index, r) == j['id']) ||
              j['state'] == 'indexed' && _proofRoute(t, index, j) != null) {
            next.add(work.id);
            break;
          }
        }
      }
    }
    lib.setPrepared(next);
    _session?.changed();
  }

  final _unstable = <String, int>{};
  bool fragile(Work w) => (_unstable[viewingKey(w)] ?? 0) > _now;
  void markUnstable(Work w, int i, int route) {
    if (!_active(_epoch) || !lib.networkSearch || w.online == null || _auto[viewingKey(w)] == false) return;
    final ep = w.online!.episodes[i];
    if (ep.pinned || route >= ep.routes.length || ep.watched) return;
    final cloud = ep.routes[route].url.startsWith('private:q.');
    if (!cloud && ep.routes.any((r) => r.url.startsWith('private:q.'))) return;
    _unstable.removeWhere((_, end) => end <= _now);
    final key = viewingKey(w);
    if ((_unstable[key] ?? 0) > _now + 42600) return;
    _unstable.remove(key);
    while (_unstable.length >= 100) {
      _unstable.remove(_unstable.keys.first);
    }
    _unstable[key] = _now + 43200;
    unawaited(_save());
    final e = _epoch;
    unawaited(() async {
      try {
        for (final n in upcoming(w, i, 2)) {
          if (!_active(e) || !lib.networkSearch || lib.resolve(w) == null || !fragile(w)) return;
          await _queue(w, n, e, night: true, manual: false);
        }
        if (_active(e)) _schedule(2);
      } on Object {
        /* play remains independent of cache availability */
      }
    }());
  }

  bool automatic(Work w) => w.online != null && (_auto[viewingKey(w)] ?? (lib.following(w) || fragile(w)));
  bool searching(Work w, int i) =>
      _tasks.values.any((v) => v['work'] == viewingKey(w) && v['state'] == 'pending' && _index(w, v) == i);

  Future<String> run(Work w, int i, WatchRequest req) async {
    if (lib.kids || w.online == null || mediaSlot(w, i) == null) return '请先选择一部影片或明确的正片集数';
    final e = _epoch;
    try {
      await _ensure();
      if (!await _paired(e)) return '请先连接家庭助手';
      if (!lib.networkSearch &&
          !const {
            WatchAction.stopSeason,
            WatchAction.stopOptimize,
            WatchAction.stopCloud,
            WatchAction.stop,
            WatchAction.cancel,
            WatchAction.status,
            WatchAction.switchReady,
          }.contains(req.action)) {
        return '请先开启联网搜索';
      }
      final key = viewingKey(w);
      switch (req.action) {
        case WatchAction.fillSeason:
        case WatchAction.stopSeason:
        case WatchAction.optimize:
        case WatchAction.stopOptimize:
          final season = mediaSlot(w, i)!.season;
          final fill = req.action == WatchAction.fillSeason || req.action == WatchAction.stopSeason;
          final enable = req.action == WatchAction.fillSeason || req.action == WatchAction.optimize;
          if (season == 0 || !lib.following(w) || lib.hidden(w)) return '请先将这部剧加入追剧';
          final policy = fill ? 'season:$key:$season' : 'better:$key';
          if (enable) {
            final granted = await _pc(
              e,
              (_, caps) async =>
                  caps['gaps311'] == true &&
                  (fill ? caps['importShares'] == true && caps['follow25'] != null : caps['rescue29'] == true),
            );
            if (!granted || !_active(e) || !lib.networkSearch || !lib.following(w) || lib.hidden(w)) {
              return '家庭助手尚未就绪';
            }
            _auto[policy] = true;
            _lastUpgrade = -600;
          } else {
            _auto.remove(policy);
          }
          policyVersion++;
          await _save();
          return fill ? (enable ? '会补齐本季已播的夸克版本' : '已停止补齐本季') : (enable ? '会自动寻找更清晰的版本' : '已停止自动优选');
        case WatchAction.stopCloud:
          _auto.remove('pan:$key');
          for (final job in _tasks.values) {
            if (job['work'] == key && job['upgrade'] == true && job['state'] == 'pending') job['state'] = 'cancel';
          }
          await _save();
          return '已停止自动转存';
        case WatchAction.prepareCloud:
          if (!lib.following(w) || lib.hidden(w)) return '请先将这部剧加入追剧';
          final capable = await _pc(e, (_, caps) async => caps['rescue29'] == true && caps['importShares'] == true);
          if (!capable || !_active(e) || !lib.networkSearch || !lib.following(w)) return '家庭助手尚未授权转存';
          _auto['pan:$key'] = true;
          _lastUpgrade = -600;
          await _save();
          return '将按观看进度补充夸克版本';
        case WatchAction.switchReady:
          final session = _session;
          if (session == null || session.key != key || !session.request(i)) return '这一集还没有可以切换的新版本';
          return '正在切换到准备好的版本';
        case WatchAction.saveReady:
          return await _start(w, i, e, true);
        case WatchAction.rescue:
        case WatchAction.verify:
          return await _start(w, i, e, req.action == WatchAction.rescue && req.save);
        case WatchAction.cancel:
          return await _cancel(w, i, e);
        case WatchAction.status:
          return _status(w, i);
        default:
          return await _cache(w, i, e, req);
      }
    } on CacheRejected catch (ex) {
      return switch (ex.status) {
        507 => '家庭缓存空间或队列已满，未继续添加',
        401 || 403 => '家庭缓存需要重新配对',
        _ => '暂时无法准备这个版本，请继续在线播放',
      };
    } on Object {
      return '暂时无法连接家庭助手，请稍后再试';
    } finally {
      if (_active(e)) _schedule(2);
    }
  }

  Future<void> act(Work w, int i, WatchAction action) async {
    final e = _epoch;
    final text = await run(w, i, WatchRequest(action));
    if (_valid(e)) {
      if (_pair == null) {
        banner.value = text;
        _hide?.cancel();
        _hide = Timer(const Duration(seconds: 4), () => banner.value = null);
      } else {
        _say(text);
      }
    }
  }

  List<(String, WatchAction)> actions(Work w, int i) {
    if (!lib.networkSearch || mediaSlot(w, i) == null) return [];
    final auto = automatic(w);
    return [
      ('提前缓存', WatchAction.cache),
      if (lib.following(w))
        (cloudEnabled(w) ? '停止夸克自动转存' : '开启夸克自动转存', cloudEnabled(w) ? WatchAction.stopCloud : WatchAction.prepareCloud),
      if (lib.following(w) && w.online!.series) ...[
        if (fillsSeason(w, mediaSlot(w, i)!.season))
          ('停止补齐本季', WatchAction.stopSeason)
        else
          ('补齐本季到夸克', WatchAction.fillSeason),
        if (_optimize(w)) ('停止画质优选', WatchAction.stopOptimize) else ('自动优选画质', WatchAction.optimize),
      ],
      if (w.online!.series) (auto ? '停止智能缓存' : '智能缓存后续剧集', auto ? WatchAction.stop : WatchAction.automatic),
      if (searching(w, i))
        ('取消寻找片源', WatchAction.cancel)
      else ...[
        if (_tasks.values.any(
          (j) =>
              _index(w, j) == i &&
              j['state'] == 'verified' &&
              (j['better'] != true || (j['qualityTier'] as int? ?? 0) >= 2),
        ))
          ('保存到夸克', WatchAction.saveReady),
        ('寻找更好的片源', WatchAction.rescue),
      ],
    ];
  }

  ViewingSession begin(Work w) {
    banner.value = null;
    return _session = _Session(this, w);
  }
}

class WatchNotice extends StatelessWidget {
  const WatchNotice(this.library, {super.key});
  final LivingLibrary library;
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ValueListenableBuilder<String?>(
      valueListenable: WatchHub.of(library).banner,
      builder:
          (context, value, _) =>
              value == null
                  ? const SizedBox.shrink()
                  : Align(
                    alignment: const Alignment(0, .81),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: const Color(0xeb1b1b21),
                        borderRadius: BorderRadius.circular(36),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 11),
                        child: Text(
                          value,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w500,
                            decoration: TextDecoration.none,
                          ),
                        ),
                      ),
                    ),
                  ),
    ),
  );
}
