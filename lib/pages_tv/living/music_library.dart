import 'dart:convert';

import 'package:flutter/services.dart';

import 'library.dart';

enum MusicMode {
  ordered('顺序播放'),
  shuffled('随机播放'),
  loop('列表循环'),
  repeat('单曲循环');

  const MusicMode(this.label);
  final String label;
}

/// Explicit skips always switch tracks. Only automatic advances honor stop
/// at end or repeat-one. A shuffled queue visits each track once per pass.
class MusicQueue {
  MusicQueue(int length, int index, this.mode) : _order = List.generate(length, (i) => i), _cursor = index {
    if (mode == MusicMode.shuffled) {
      _order.removeAt(index);
      _order.shuffle();
      _order.insert(0, index);
      _cursor = 0;
    }
  }

  MusicMode mode;

  void selectMode(MusicMode next) {
    if (next == mode) return;
    final selected = current;
    if (next == MusicMode.shuffled) {
      _order.remove(selected);
      _order.shuffle();
      _order.insert(0, selected);
      _cursor = 0;
    } else if (mode == MusicMode.shuffled) {
      _order.sort();
      _cursor = _order.indexOf(selected);
    }
    mode = next;
  }

  final List<int> _order;
  int _cursor;

  int get current => _order[_cursor];
  int get cursor => _cursor;
  List<int> get order => List.unmodifiable(_order);

  bool advance({int? skip}) {
    if (skip == null) {
      if (mode == MusicMode.repeat) return true;
      if (mode == MusicMode.ordered && _cursor == _order.length - 1) return false;
    }
    _cursor = (_cursor + (skip ?? 1)) % _order.length;
    return true;
  }
}

bool isSongUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      const {'https', 'http'}.contains(uri.scheme) &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.host.contains('%') &&
      !value.contains(RegExp(r'[\s\\]')) &&
      uri.port > 0 &&
      uri.port <= 65535;
}

class MusicTrack {
  const MusicTrack({
    required this.title,
    required this.asset,
    required this.artist,
    required this.album,
    this.lyrics = '',
    this.work,
  });

  factory MusicTrack.bundled(Work work, String lyrics) =>
      MusicTrack(title: work.title, asset: work.asset, artist: '纯音乐', album: '客厅试听曲', work: work, lyrics: lyrics);

  final String title;
  final String asset;
  final String artist;
  final String album;
  final String lyrics;
  final Work? work;

  MusicTrack withLyrics(String value) =>
      MusicTrack(title: title, asset: asset, artist: artist, album: album, work: work, lyrics: value);
}

const _vault = MethodChannel('living/vault');
const _key = 'living.music.v1';

Future<Map<String, dynamic>> _read() async {
  final raw = await _vault.invokeMethod<String>('read', _key);
  if (raw == null) return {};
  return jsonDecode(raw) as Map<String, dynamic>;
}

Future<String?> loadMusicLyrics(Work work) async {
  if (!work.isMusic) return null;
  try {
    final lyrics = (await _read())['lyrics'] as Map<String, dynamic>?;
    return lyrics?[work.id] as String?;
  } on Object {
    // A failed local read must not block playback of bundled music.
    return null;
  }
}

Future<List<MusicTrack>> readSongs(List<Work> bundled) async {
  final data = await _read();
  final lyrics = data['lyrics'] as Map<String, dynamic>? ?? {};
  final songs = [for (final work in bundled) MusicTrack.bundled(work, lyrics[work.id] as String? ?? '')];
  final entries = data['songs'] as List<dynamic>? ?? [];
  for (final row in entries.cast<Map<String, dynamic>>()) {
    final url = row['asset'] as String;
    if (!isSongUrl(url)) throw const FormatException('Invalid music source');
    songs.add(
      MusicTrack(
        asset: url,
        title: row['title'] as String,
        artist: row['artist'] as String,
        album: row['album'] as String,
        lyrics: row['lyrics'] as String,
      ),
    );
  }
  return songs;
}

Future<void> saveSongs(List<MusicTrack> songs) async {
  final lyrics = {
    for (final song in songs)
      if (song.work != null && song.lyrics.isNotEmpty) song.work!.id: song.lyrics,
  };
  final remote = [
    for (final song in songs)
      if (song.work == null)
        {'title': song.title, 'asset': song.asset, 'artist': song.artist, 'album': song.album, 'lyrics': song.lyrics},
  ];
  if (remote.isEmpty && lyrics.isEmpty) return _vault.invokeMethod<void>('delete', _key);
  final value = jsonEncode({'songs': remote, 'lyrics': lyrics});
  if (utf8.encode(value).length > 3 * 1024 * 1024) throw const FormatException('Music storage limit exceeded');
  await _vault.invokeMethod<void>('write', {'key': _key, 'value': value});
}
