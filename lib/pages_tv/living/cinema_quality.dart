import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'cinema_format.dart';
import 'playback_preferences.dart';
import 'vod_library.dart';
import 'vod_quality.dart';

String _digest(Object value) => sha256.convert(utf8.encode(jsonEncode(value))).toString();

/// These tags are the only source metadata shown to a viewer. Do not echo
/// raw station labels: third party feeds can include arbitrary text or URLs.
class _Format {
  _Format(VodRoute route) {
    final name = route.name.toUpperCase();
    resolution = resolutionLabel(name);
    audio = _audio.firstMatch(name)?.group(0);
    codec = _codecs.entries.where((e) => e.key.hasMatch(name)).firstOrNull?.value;
    demanding = resolution == '8K' || _demanding.hasMatch(name);
    private = route.url.startsWith('private:');
    final Object identity;
    if (private) {
      // q.<binding slot>.<file ID> groups episodes in the same quality tier
      // across a binding. A new binding gets an unrelated random slot.
      final slot = _quark.firstMatch(route.url)?[1];
      identity = [if (slot != null) 'q' else 'file', slot ?? route.url, resolution, audio, codec, demanding];
    } else {
      final uri = Uri.tryParse(route.url);
      identity = ['public', route.sourceId, uri?.scheme, uri?.host, uri?.port, route.name];
    }
    id = _digest(identity);
  }
  static final _codecs = {
    RegExp(r'DOLBY[ ._-]?VISION|杜比视界'): 'Dolby Vision',
    RegExp(r'AV1(?!\d)'): 'AV1',
    RegExp(r'REMUX'): 'REMUX',
    RegExp(r'HEVC|[HX][. -]?265'): 'HEVC',
    RegExp(r'AVC|[HX][. -]?264'): 'AVC',
    RegExp('HDR'): 'HDR',
  };
  static final _audio = RegExp('国语|粤语|原声|英语|日语|韩语|普通话|双语|国粤双音轨');
  static final _demanding = RegExp(r'AV1(?!\d)|REMUX|DOLBY[ ._-]?VISION|杜比视界');
  static final _quark = RegExp(r'^private:q\.([A-Za-z0-9_-]+)\.');
  late final String? resolution, audio, codec;
  late final bool private, demanding;
  late final String id;
}

enum _Issue { none, failed, stalled, unsupported, confirmedCut, otherCut }

class _Record {
  _Record(this.time, this.startup, this.debt, this.issue, [this.attempts = 0, this.failures = 0]);
  final int attempts, failures;

  // Keep roughly the most recent 8-16 verified outcomes. HTTP hints and
  // wrong cuts never enter the estimator.
  static _Record outcome(_Record? previous, int now, int startup, int debt, _Issue issue) {
    final halve = (previous?.attempts ?? 0) >= 16;
    final attempts = (previous?.attempts ?? 0) ~/ (halve ? 2 : 1);
    final failed = (previous?.failures ?? 0) ~/ (halve ? 2 : 1);
    return _Record(now, startup, debt, issue, attempts + 1, failed + (issue == _Issue.none ? 0 : 1));
  }

  final int time;
  final int startup;
  final int debt;
  final _Issue issue;

  List<int> encode() => [time, startup, debt, issue.index, attempts, failures];

  static _Record? decode(Object? value) {
    if (value case [final int t, final int ms, final int debt, final int issue, ...final stats]) {
      if (ms >= 0 && ms <= 30000 && debt >= 0 && debt <= 4 && issue >= 0 && issue < _Issue.values.length) {
        if (stats.isEmpty) return _Record(t, ms, debt, _Issue.values[issue]);
        if (stats case [final int n, final int failed]) {
          if (n >= 0 && n <= 16 && failed >= 0 && failed <= n) {
            return _Record(t, ms, debt, _Issue.values[issue], n, failed);
          }
        }
      }
    }
    return null;
  }
}

/// A per-member route history. Lower cost wins. Probe results stay ephemeral;
/// only confirmed playback and decoder/network outcomes enter the vault.
class CinemaQuality {
  CinemaQuality(String member, {DateTime Function()? now})
    : _clock = now ?? DateTime.now,
      _key = 'cinema.quality.v1.${_digest(member)}';
  static const _vault = MethodChannel('living/vault');
  static const _limit = 256;
  static const _day = Duration.millisecondsPerDay;
  static final _formats = Expando<_Format>();
  static final _hex = RegExp(r'^[a-f0-9]{64}$');
  final DateTime Function() _clock;
  final String _key;
  final _records = <String, _Record>{};
  bool _dirty = false;
  Future<void>? _writing;

  static _Format _format(VodRoute route) => _formats[route] ??= _Format(route);
  static String fingerprint(VodRoute route) => _format(route).id;

  static String versionLabel(VodRoute route, int index) {
    final f = _format(route);
    return ['版本 ${index + 1}', f.resolution, f.audio, f.codec].nonNulls.join(' · ');
  }

  String label(VodRoute route, int index) => versionLabel(route, index);

  int get _now => _clock().millisecondsSinceEpoch;
  static bool _fresh(_Record value, int now) => value.time <= now && value.time > now - 30 * _day;

  Future<void> load() async {
    try {
      final raw = await _vault.invokeMethod<String>('read', _key);
      if (raw == null || raw.length > 65536) return;
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return;
      final now = _now;
      for (final e in map.entries) {
        if (_records.length >= _limit) break;
        if (!_hex.hasMatch(e.key)) continue;
        final entry = _Record.decode(e.value);
        if (entry != null && _fresh(entry, now)) {
          _records.putIfAbsent(e.key, () => entry);
        } else {
          _dirty = true;
        }
      }
      if (_dirty) await flush();
    } on Exception {
      // No history on this device, or the vault is temporarily unavailable.
    }
  }

  Future<void> flush() {
    final now = _now;
    final before = _records.length;
    _records.removeWhere((_, record) => !_fresh(record, now));
    if (before != _records.length) _dirty = true;
    if (!_dirty) return _writing ?? Future.value();
    _dirty = false;
    final pending = (_writing ?? Future.value()).then((_) async {
      final snapshot = {for (final e in _records.entries) e.key: e.value.encode()};
      try {
        await _vault.invokeMethod<void>('write', {'key': _key, 'value': jsonEncode(snapshot)});
      } on Exception {
        // Keep in-memory statistics and retry on a subsequent flush.
        _dirty = true;
      }
    });
    return _writing = pending;
  }

  _Record? _read(String id, int now) {
    final data = _records[id];
    return data != null && _fresh(data, now) ? data : null;
  }

  void _write(String id, _Record value) {
    _records.remove(id);
    if (_records.length >= _limit) _records.remove(_records.keys.first);
    _records[id] = value;
    _dirty = true;
  }

  // A catalogue refresh may restore the default server or change its index.
  // Match the exact asset and reference duration separately from CDN health.
  // Only the digest is stored. A signed Quark URL is never supplied here.
  String _cut(VodRoute route, int totalMs) => _digest(['cut', route.url, totalMs]);

  bool incompatible(VodEpisode episode, VodRoute route) {
    if (episode.duration <= 0 || episode.resume <= Duration.zero) return false;
    final now = _now;
    final cut = _read(_cut(route, episode.duration), now);
    return cut != null && cut.issue == _Issue.otherCut && now - cut.time < 7 * _day;
  }

  void differentCut(VodEpisode episode, VodRoute route) {
    if (episode.duration <= 0 || episode.resume <= Duration.zero) return;
    _write(_cut(route, episode.duration), _Record(_now, 0, 0, _Issue.otherCut));
  }

  void success(VodRoute route, Duration startup, {Duration? total}) {
    if (total != null && total > Duration.zero) {
      _write(_cut(route, total.inMilliseconds), _Record(_now, 0, 0, _Issue.confirmedCut));
    }
    final now = _now;
    final id = _format(route).id;
    final old = _read(id, now);
    _records.remove(_exact(route));
    final ms = startup.inMilliseconds.clamp(1, 30000);
    final average = old == null || old.startup == 0 || now - old.time > 7 * _day ? ms : (old.startup + ms * 2) ~/ 3;
    _write(id, _Record.outcome(old, now, average, (old?.debt ?? 0) ~/ 2, _Issue.none));
  }

  void failure(VodRoute route, {bool unsupported = false, bool stalled = false}) {
    final now = _now;
    final id = _format(route).id;
    final old = _read(id, now);
    if (!stalled) {
      final key = _exact(route);
      final last = _read(key, now);
      _write(
        key,
        _Record.outcome(
          last != null && now - last.time < 12 * 3600000 ? last : null,
          now,
          0,
          0,
          unsupported ? _Issue.unsupported : _Issue.failed,
        ),
      );
    }
    final issue =
        unsupported
            ? _Issue.unsupported
            : stalled
            ? _Issue.stalled
            : _Issue.failed;
    _write(id, _Record.outcome(old, now, old?.startup ?? 0, ((old?.debt ?? 0) + 1).clamp(1, 4), issue));
  }

  // One small, bounded history per time band and delivery path. Keep the
  // site-specific history separate: mirrors never inherit codec errors.
  static String network(VodRoute route) {
    if (route.url.startsWith('private:')) return fingerprint(route);
    final uri = Uri.tryParse(route.url);
    return uri != null && uri.host.isNotEmpty && (uri.scheme == 'https' || uri.scheme == 'http')
        ? uri.origin
        : fingerprint(route);
  }

  String _band(VodRoute route) {
    final hour = _clock().hour;
    return _digest(['flow3', network(route), hour >= 18 && hour < 24]);
  }

  // One-second observations, not wall time. Reuse the bounded vault codec:
  // startup stores EWMA in per-mille, debt the consecutive poor windows.
  void flow(VodRoute route, int seconds, int blocked) {
    if (seconds < 1 || blocked < 0 || blocked > seconds || seconds < 8 && blocked < 2) return;
    final id = _band(route);
    final now = _now;
    final old = _read(id, now);
    final rate = 1000 * blocked ~/ seconds;
    final prior = old == null || now - old.time > 7 * _day ? null : old;
    final average = prior == null ? rate : (prior.startup + 2 * rate) ~/ 3;
    final poor = rate >= 50 && blocked >= 2;
    final debt = poor ? ((prior?.debt ?? 0) + 1).clamp(1, 4) : (prior?.debt ?? 0) ~/ 2;
    _write(id, _Record(now, average, debt, poor ? _Issue.stalled : _Issue.none));
  }

  // Require repeated real stalls, not a single slow probe. The band belongs
  // to this member, delivery host and time of day, never an entire subscription.
  bool reliable(VodRoute route) {
    final memory = _read(_format(route).id, _now);
    return memory != null &&
        memory.attempts >= 2 &&
        memory.failures == 0 &&
        memory.issue == _Issue.none &&
        memory.startup > 0 &&
        memory.startup < 2400 &&
        _now - memory.time < 24 * 3600000;
  }

  // A bad file is not a failed station. Keep per-link evidence independent
  // of format and time-band stats, and drop it on actual recovery.
  String _exact(VodRoute route) => _digest(['link311', route.sourceId, route.url]);

  bool unavailable(VodRoute route) {
    final record = _read(_exact(route), _now);
    return record != null && record.attempts >= 2 && _now - record.time < 12 * 3600000;
  }

  bool cooling(VodRoute route) {
    final record = _read(_exact(route), _now);
    if (record == null || record.attempts < 3) return false;
    final minutes = switch (record.attempts) {
      3 => 1,
      4 => 5,
      _ => 15,
    };
    return _now - record.time < minutes * 60000;
  }

  bool needsReserve(VodRoute route) {
    final record = _read(_band(route), _now);
    return record != null && record.debt >= 2 && record.startup >= 50 && _now - record.time < 12 * 3600000;
  }

  int _pressure(VodRoute route, int now) {
    final sample = _read(_band(route), now);
    if (sample == null) return 0;
    final age = now - sample.time;
    final pressure = (sample.startup * 25).clamp(0, 5000);
    return pressure * (7 * _day - age).clamp(0, 7 * _day) ~/ (7 * _day) +
        (age < 300000 && sample.debt > 0 ? sample.debt * 2100 : 0);
  }

  List<int> order(
    VodEpisode item, {
    Map<int, VodSample> samples = const {},
    Set<int> inconclusive = const {},
    SeasonPlayback? preferences,
  }) {
    final now = _now;
    final scores = <int, int>{};
    final seen = <String>{};
    final proven = item.duration > 0 || item.position > 0;
    final prior =
        proven && item.route >= 0 && item.route < item.routes.length ? _format(item.routes[item.route]) : null;
    for (final (i, route) in item.routes.indexed) {
      if (!seen.add(route.url)) continue;
      final f = _format(route);
      final memory = _read(f.id, now);
      final age = memory == null ? 0 : now - memory.time;
      // Approximate cost in milliseconds. Let recent startup measurements
      // fade towards the neutral estimate, and let a fresh probe revise it.
      const neutral = 2400;
      final weight = memory == null ? 0 : (7 * _day - age).clamp(0, 7 * _day);
      var score = neutral;
      if (memory != null && memory.startup > 0) score += (memory.startup - neutral - 450) * weight ~/ (7 * _day);
      final sample = samples[i];
      if (sample != null) {
        final probe = sample.mediaMs.clamp(0, 30000) + sample.firstByteMs.clamp(0, 30000) ~/ 4;
        score = (score + 2 * (probe + 700)) ~/ 3;
        // A slow multi-chunk prefix is a weak congestion signal. Never
        // promote a tiny buffered response as a measured link speed.
        final rate = sample.prefixKbps;
        if (rate != null && rate > 0) {
          final floor = switch (f.resolution) {
            '8K' || '4K' => 8000,
            '2K' || '1080P' => 3000,
            _ => 1200,
          };
          score += 1200 * (floor - rate).clamp(0, floor) ~/ floor;
        }
      }
      // A CDN declining a Range request is weak evidence only.
      if (inconclusive.contains(i)) score += 850;
      // A verified Quark file gets a stronger preference. Real throughput,
      // recent stalls, unsupported formats and trusted resumes take priority.
      if (f.private) {
        final verified = sample != null && sample.mediaMs <= 1500;
        score -= route.url.startsWith('private:q.') ? (verified ? 1900 : 730) : 130;
      }
      score += switch (f.resolution) {
        '8K' => 1200,
        '4K' || '2K' => -100,
        '720P' => 200,
        '480P' || '360P' => 500,
        _ => 0,
      };
      if (f.demanding && (memory == null || memory.startup == 0)) score += 900;
      if (prior != null) {
        if (prior.audio != null && f.audio != prior.audio) score += 400;
        if (i == item.route) score -= 2700;
      }
      // The preferred edition remains a soft choice. A proven resume,
      // incompatible cut, or recent failure takes priority.
      if (!proven && (memory == null || memory.issue == _Issue.none || age >= 2 * _day)) {
        score -= preferences?.bonus(route, f.id) ?? 0;
      }
      if (memory != null) {
        score += memory.debt * 950 * weight ~/ (7 * _day);
        if (memory.attempts > 1) {
          score += 1800 * memory.failures * weight ~/ ((memory.attempts + 2) * 7 * _day);
        }
        score += switch (memory.issue) {
          _Issue.unsupported when age < 2 * _day => 24000,
          _Issue.stalled when age < 300000 => 12000,
          _Issue.failed when age < 90000 => 11000,
          _ => 0,
        };
      }
      if (item.duration > 0 && item.resume > Duration.zero) {
        final cut = _read(_cut(route, item.duration), now);
        if (cut?.issue == _Issue.otherCut && now - cut!.time < 7 * _day) {
          score += 30000;
        } else if (cut?.issue == _Issue.confirmedCut && (memory == null || memory.issue == _Issue.none)) {
          // A cheap HTTP sample does not prove it can resume this edit.
          // Keep actual failures, including a stalled decoder, authoritative.
          score = (score - 8000).clamp(-12000, -4000);
        }
      }
      // Measured congestion outweighs a fast probe even for a known cut.
      // Incompatible cuts and explicit user locks are filtered by CinemaPlan.
      // Prefer a higher tier only after this path has actually worked.
      // No label can defeat resume, cut, audio or manual selection.
      if (!proven && !f.demanding && reliable(route) && !needsReserve(route)) {
        score -= switch (f.resolution) {
          '4K' => 420,
          '2K' => 320,
          '1080P' => 210,
          _ => 0,
        };
      }
      scores[i] = score + _pressure(route, now) + (cooling(route) ? 60000 : 0);
    }
    return scores.keys.toList()..sort((a, b) {
      final comparison = scores[a]!.compareTo(scores[b]!);
      if (comparison != 0) return comparison;
      // The catalogue may already have moved the cursor off an expired
      // binding even when this episode has no viewing history.
      if (a != b && a == item.route) return -1;
      if (a != b && b == item.route) return 1;
      return a.compareTo(b);
    });
  }
}
