import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:video_player/player.dart';

import 'cinema_format.dart';
import 'vod_library.dart';

String _token(Object value) => sha256.convert(utf8.encode(jsonEncode(value))).toString();

/// Track IDs are meaningful only within the current stream.
List<MediaTrack> selectableTracks(List<MediaTrack> source) {
  final counts = <String?, int>{};
  for (final t in source) {
    counts[t.id] = (counts[t.id] ?? 0) + 1;
  }
  return [
    for (final t in source)
      if (t.supported && (t.id ?? '').isNotEmpty && t.id != 'null' && counts[t.id] == 1) t,
  ];
}

// Media3 exposes a localized display name and a label, not a stable
// language field. Keep variants distinct and never guess from track order.
final _languages = {
  for (final entry
      in const {
        'yue': r'粤语|粵語|广东话|廣東話|cantonese|\byue\b',
        'zh-hant': r'繁体|繁體|繁中|traditional chinese|zh[-_](?:hant|tw|hk)',
        'zh-hans': r'简体|簡體|简中|簡中|simplified chinese|zh[-_](?:hans|cn)',
        'zh': r'中文|汉语|漢語|普通话|普通話|国语|國語|mandarin|chinese|\b(?:zh|chi|zho|cmn)\b',
        'en': r'英文|英语|英語|english|\b(?:en|eng)\b',
        'ja': r'日语|日語|日文|日本語|japanese|\b(?:ja|jpn)\b',
        'ko': r'韩语|韓語|韩文|韓文|한국어|korean|\b(?:ko|kor)\b',
        'fr': r'法语|法語|french|français|\b(?:fr|fra|fre)\b',
        'de': r'德语|德語|german|deutsch|\b(?:de|deu|ger)\b',
        'es': r'西班牙语|西班牙語|spanish|español|\b(?:es|spa)\b',
      }.entries)
    RegExp(entry.value, caseSensitive: false): entry.key,
};

String _label(MediaTrack track) =>
    [track.label, track.name].nonNulls.map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).join(' ');

/// Voice only selects an explicitly labelled Chinese track with a unique
/// current-stream ID. Keep an existing Chinese choice before preferring Hans.
MediaTrack? mandarinAudio(List<MediaTrack> tracks) {
  final explicit = RegExp(r'国语|國語|普通话|普通話|\bmandarin\b|\bcmn\b');
  final excluded = RegExp(r'粤语|粵語|广东话|cantonese|评论|解说|口述|导评|commentary|description');
  final candidates = selectableTracks(
    tracks,
  ).where((t) => t.type == 'audio' && explicit.hasMatch(_label(t)) && !excluded.hasMatch(_label(t)));
  return candidates.where((t) => t.selected).firstOrNull ?? candidates.singleOrNull;
}

MediaTrack? chineseSubtitles(List<MediaTrack> tracks) {
  final choices = <String, MediaTrack>{};
  for (final track in selectableTracks(tracks)) {
    if (track.type != 'sub') continue;
    final label = _label(track);
    final language = _languages.entries.where((e) => e.value.startsWith('zh') && e.key.hasMatch(label)).firstOrNull;
    if (language == null) continue;
    if (track.selected) return track;
    choices.putIfAbsent(language.value, () => track);
  }
  return choices['zh-hans'] ?? choices['zh'] ?? choices['zh-hant'];
}

String? _kind(String type, String label) {
  final value =
      type == 'video'
          ? resolutionLabel(label)
          : _languages.entries.where((e) => e.key.hasMatch(label)).firstOrNull?.value;
  return value == null ? null : _token(value);
}

/// One encrypted snapshot per member and stable work ID, subdivided by
/// season. An empty season map means opted in, no manual choice yet.
class PlaybackPreferences {
  PlaybackPreferences(String member, String work) : _key = 'cinema.preferences.v1.${_token([member, work])}';
  static const _vault = MethodChannel('living/vault');
  static final _digest = RegExp(r'^[a-f0-9]{64}$');
  static const _keys = {'version', 'resolution', 'language', 'audio', 'sub', 'video', 'audioId', 'subId', 'videoId'};
  final String _key;
  final _seasons = <int, Map<String, String>>{};
  Future<void> _writing = Future.value();
  bool failed = false;
  bool _readable = true;

  Future<void> load() async {
    try {
      final raw = await _vault.invokeMethod<String>('read', _key);
      if (raw == null || raw.length > 1024 * 1024) return;
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return;
      for (final e in map.entries) {
        final n = int.tryParse(e.key);
        final data = e.value;
        if (n == null || n < 1 || n > 999 || data is! Map<String, dynamic>) continue;
        if (!data.entries.every(
          (v) =>
              _keys.contains(v.key) &&
              v.value is String &&
              ((v.key == 'sub' && v.value == 'off') || _digest.hasMatch(v.value as String)),
        )) {
          continue;
        }
        _seasons[n] = Map<String, String>.from(data);
      }
    } on Exception {
      // Never overwrite another season when the vault is locked.
      _readable = false;
    }
  }

  SeasonPlayback? forEpisode(VodEpisode item) {
    final n = episodeNumber(item.name)?.season;
    return n == null || !_readable ? null : SeasonPlayback._(this, n);
  }

  void _save(int n, Map<String, String>? values) {
    if (values == null) {
      _seasons.remove(n);
    } else {
      _seasons[n] = Map.of(values);
    }
    _writing = _writing.then((_) async {
      try {
        if (_seasons.isEmpty) {
          await _vault.invokeMethod<void>('delete', _key);
        } else {
          await _vault.invokeMethod<void>('write', {
            'key': _key,
            'value': jsonEncode({for (final e in _seasons.entries) e.key.toString(): e.value}),
          });
        }
        failed = false;
      } on Exception {
        failed = true;
      }
    });
  }

  Future<void> flush() => _writing;
}

/// Session choices survive a retry, but cross episodes only after opt-in.
class SeasonPlayback {
  SeasonPlayback._(this._store, this.season) : _values = {...?_store._seasons[season]};
  final PlaybackPreferences _store;
  final int season;
  final Map<String, String> _values;
  bool get enabled => _store._seasons.containsKey(season);

  void remember(bool value) {
    if (value == enabled) return;
    if (!value) _values.clear();
    _store._save(season, value ? _values : null);
  }

  void selectTrack(String type, MediaTrack? track) {
    if (type != 'audio' && type != 'sub' && type != 'video') return;
    _values.remove(type);
    _values.remove('${type}Id');
    if (track == null) {
      if (type == 'sub') _values[type] = 'off';
    } else {
      final label = _label(track);
      if (label.isNotEmpty) _values['${type}Id'] = _token(label);
      if (_kind(type, label) case final kind?) _values[type] = kind;
    }
    if (enabled) _store._save(season, _values);
  }

  /// Null means leave the native default alone. Only explicit subtitle
  /// disabling may send a null ID to the decoder.
  ({String? id})? match(String type, List<MediaTrack> tracks) {
    final kind = _values[type];
    final identity = _values['${type}Id'];
    if (tracks.isEmpty || (kind == null && identity == null)) return null;
    if (type == 'sub' && kind == 'off') return (id: null);
    final usable = selectableTracks(tracks);
    final exact = usable.where((t) => _token(_label(t)) == identity).toList();
    final matches =
        exact.isNotEmpty || kind == null ? exact : usable.where((t) => _kind(type, _label(t)) == kind).toList();
    if (matches.length != 1) return null;
    return (id: matches.single.id);
  }

  // Use the quality service's source fingerprint, never an episode index.
  void selectVersion(VodRoute? route, String? fingerprint) {
    _values.remove('version');
    _values.remove('resolution');
    _values.remove('language');
    if (route != null && fingerprint != null) {
      _values['version'] = fingerprint;
      if (_kind('video', route.name) case final value?) _values['resolution'] = value;
      if (_kind('audio', route.name) case final value?) _values['language'] = value;
    }
    if (enabled) _store._save(season, _values);
  }

  int bonus(VodRoute route, String fingerprint) {
    if (!enabled || _values.isEmpty) return 0;
    final audio = _values['audio'] ?? _values['language'];
    final video = _values['video'] ?? _values['resolution'];
    var result = _values['version'] == fingerprint ? 2600 : 0;
    if (audio != null && audio == _kind('audio', route.name)) result += 1600;
    if (video != null && video == _kind('video', route.name)) result += 1100;
    return result;
  }
}
