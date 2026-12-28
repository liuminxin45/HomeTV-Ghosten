import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:xml/xml.dart';
import 'package:xml/xml_events.dart';

// Opt-in network playback check. This VOD sample is never a default channel.
const liveDemoUrl = 'https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8';

/// Deliberately safe for display. HTTP exceptions may contain subscription tokens.
class LiveError implements Exception {
  const LiveError(this.message);
  final String message;
}

Uri liveUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null || !['http', 'https'].contains(uri.scheme) || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
    throw const LiveError('请输入完整的 HTTP 或 HTTPS 地址，不要在主机名前填写账号密码。');
  }
  return uri;
}

class LiveChannel {
  const LiveChannel(this.id, this.name, this.url, this.group, this.tvgId, this.tvgName);
  factory LiveChannel.fromJson(List<dynamic> data) {
    final v = data.cast<String>();
    return LiveChannel(v[0], v[1], v[2], v[3], v[4], v[5]);
  }
  final String id;
  final String name;
  final String url;
  final String group;
  final String tvgId;
  final String tvgName;

  List<String> toJson() => [id, name, url, group, tvgId, tvgName];
}

class LiveSource {
  const LiveSource({
    required this.id,
    required this.name,
    required this.url,
    this.playlist = true,
    this.guide = '',
    this.suggestedGuide = '',
    this.channels = const [],
  });
  factory LiveSource.fromJson(Map<String, dynamic> data) => LiveSource(
    id: data['id'] as String,
    name: data['name'] as String,
    url: data['url'] as String,
    playlist: data['playlist'] as bool,
    guide: data['guide'] as String,
    suggestedGuide: data['suggested'] as String,
    channels: (data['channels'] as List<dynamic>).cast<List<dynamic>>().map(LiveChannel.fromJson).toList(),
  );
  final String id;
  final String name;
  final String url;
  final bool playlist;
  final String guide;
  final String suggestedGuide;
  final List<LiveChannel> channels;

  LiveSource withChannels(List<LiveChannel> items, {String suggested = ''}) => LiveSource(
    id: id,
    name: name,
    url: url,
    playlist: playlist,
    guide: guide,
    suggestedGuide: suggested,
    channels: items,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'url': url,
    'playlist': playlist,
    'guide': guide,
    'suggested': suggestedGuide,
    'channels': channels,
  };

  LiveSource single() => withChannels([LiveChannel('$id:single', name, liveUrl(url).toString(), '单个频道', '', name)]);
}

final _http = RegExp('^https?://', caseSensitive: false);
final _attr = RegExp(r'''([\w-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s,]+))''');
Map<String, String> _attributes(String line) => {
  for (final match in _attr.allMatches(line)) match[1]!.toLowerCase(): (match[2] ?? match[3] ?? match[4]!).trim(),
};

String _label(String? value) {
  final text = value?.trim() ?? '';
  return text.length > 128 ? text.substring(0, 128) : text;
}

String? _resolved(Uri base, String value) {
  try {
    return liveUrl(base.resolve(value).toString()).toString();
  } on Exception {
    return null;
  }
}

/// Parse extended M3U. HLS media and variant playlists describe one channel,
/// never separate channels for the video segments or resolutions.
LiveSource parseM3u(LiveSource source, Uri base, String body) {
  final channels = <LiveChannel>[];
  final urls = <String>{};
  final occurrences = <String, int>{};
  var suggested = '';
  var attrs = <String, String>{};
  var label = '';
  var extended = false;
  for (final raw in const LineSplitter().convert(body)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXT-X-')) return source.single();
    if (line.startsWith('#EXTM3U')) {
      extended = true;
      final header = _attributes(line);
      final hint = header['url-tvg'] ?? header['x-tvg-url'] ?? '';
      if (hint.isNotEmpty) suggested = _resolved(base, hint.split(',').first.trim()) ?? '';
      continue;
    }
    if (line.startsWith('#EXTINF:')) {
      extended = true;
      // Quoted attributes often contain commas.
      var quoted = false;
      var split = 0;
      for (; split < line.length; split++) {
        if (line[split] == '"') quoted = !quoted;
        if (!quoted && line[split] == ',') break;
      }
      attrs = _attributes(line.substring(0, split));
      label = split == line.length ? '' : _label(line.substring(split + 1));
      continue;
    }
    if (line.startsWith('#EXTGRP:')) attrs['group-title'] = line.substring(8).trim();
    if (line.startsWith('#')) continue;
    final url = extended || line.startsWith(_http) ? _resolved(base, line) : null;
    if (url != null && urls.add(url)) {
      final tvgId = _label(attrs['tvg-id']);
      final tvgName = _label(attrs['tvg-name']);
      final group = _label(attrs['group-title']);
      final name = [label, tvgName, tvgId, '频道 ${channels.length + 1}'].firstWhere((s) => s.isNotEmpty);
      // Keep the same selection across signed stream URL changes.
      final identity = tvgId.isEmpty ? name : tvgId;
      final occurrence = occurrences.update(identity, (i) => i + 1, ifAbsent: () => 1);
      channels.add(
        LiveChannel(
          '${source.id}:$occurrence:$identity',
          name,
          url,
          group.isEmpty ? source.name : group,
          tvgId,
          tvgName,
        ),
      );
      if (channels.length > 5000) throw const LiveError('频道过多，请拆分列表，每个来源最多 5000 个频道。');
    }
    attrs = {};
    label = '';
  }
  if (channels.isEmpty) throw const LiveError('没有找到 HTTP 或 HTTPS 频道，请检查 M3U 地址。');
  return source.withChannels(channels, suggested: suggested);
}

class LiveProgram {
  const LiveProgram(this.start, this.end, this.title);
  final DateTime start;
  final DateTime end;
  final String title;
  bool playing(DateTime now) => !now.isBefore(start) && now.isBefore(end);
}

typedef LiveGuide = Map<String, List<LiveProgram>>;

final _xmlTime = RegExp(r'^(\d{8})(\d{4}(?:\d{2})?)\s*([+-]\d{2}:?\d{2}|Z)?$');
DateTime? _time(String? value) {
  final m = _xmlTime.firstMatch(value?.trim() ?? '');
  if (m == null) return null;
  return DateTime.tryParse('${m[1]}T${m[2]}${m[3] ?? 'Z'}')?.toLocal();
}

String _normalized(String s) => s.toLowerCase().replaceAll(RegExp(r'\s+'), '');

/// Decode one channel/programme at a time and keep only the next day's guide.
Future<LiveGuide> parseXmltv(Stream<String> data, List<LiveChannel> channels, DateTime now) async {
  final aliases = <String, String>{};
  final items = <String, List<({DateTime start, DateTime? stop, String title})>>{};
  final ids = <String>{
    for (final c in channels) ...[_normalized(c.tvgId), _normalized(c.tvgName), _normalized(c.name)],
  }..remove('');
  final until = now.add(const Duration(days: 1));
  final nodes =
      data
          .toXmlEvents(validateNesting: true, validateDocument: true)
          .selectSubtreeEvents((e) => e.name == 'channel' || e.name == 'programme')
          .toXmlNodes();
  await for (final batch in nodes) {
    for (final node in batch.whereType<XmlElement>()) {
      if (node.name.local == 'channel') {
        final id = _normalized(node.getAttribute('id') ?? '');
        if (id.isEmpty) continue;
        for (final text in node.findElements('display-name')) {
          final name = _normalized(text.innerText);
          if (ids.contains(name)) {
            aliases[name] = id;
            ids.add(id);
          }
        }
        continue;
      }
      final key = _normalized(node.getAttribute('channel') ?? '');
      if (!ids.contains(key)) continue;
      final start = _time(node.getAttribute('start'));
      final stop = _time(node.getAttribute('stop'));
      if (start == null || start.isAfter(until)) continue;
      if (stop != null && (!stop.isAfter(start) || !stop.isAfter(now))) continue;
      final title = _label(node.getElement('title')?.innerText);
      if (title.isNotEmpty) (items[key] ??= []).add((start: start, stop: stop, title: title));
    }
  }
  final schedules = <String, List<LiveProgram>>{};
  for (final entry in items.entries) {
    final shows = entry.value..sort((a, b) => a.start.compareTo(b.start));
    for (final (i, show) in shows.indexed) {
      // XMLTV allows omitting stop. Use a known next start, never a fabricated duration.
      final end = show.stop ?? shows.elementAtOrNull(i + 1)?.start;
      if (end == null || !end.isAfter(now) || !end.isAfter(show.start)) continue;
      (schedules[entry.key] ??= []).add(LiveProgram(show.start, end, show.title));
    }
  }
  final guide = <String, List<LiveProgram>>{};
  for (final channel in channels) {
    for (final candidate in [channel.tvgId, channel.tvgName, channel.name]) {
      final key = _normalized(candidate);
      final list = schedules[key] ?? schedules[aliases[key]];
      if (list == null) continue;
      guide[channel.id] = list;
      break;
    }
  }
  return guide;
}

/// Both size and time limits apply to the full transfer, even with compression.
Stream<List<int>> _bounded(Stream<List<int>> stream, int limit) async* {
  var size = 0;
  await for (final chunk in stream) {
    size += chunk.length;
    if (size > limit) throw const LiveError('文件太大，请换用较小的频道列表或节目单。');
    yield chunk;
  }
}

Future<T> _read<T>(String url, int maxMb, Duration timeout, Future<T> Function(Uri, Stream<String>) parse) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  Future<T> read() async {
    var base = liveUrl(url);
    final request = await client.getUrl(base);
    final response = await request.close();
    if (response.statusCode != 200) throw const LiveError('服务器未返回有效文件，请检查地址与访问权限。');
    for (final redirect in response.redirects) {
      base = base.resolveUri(redirect.location);
    }
    final limit = maxMb * 1024 * 1024;
    var bytes = _bounded(response, limit);
    if (base.path.toLowerCase().endsWith('.gz') &&
        response.compressionState != HttpClientResponseCompressionState.decompressed) {
      bytes = _bounded(bytes.transform(gzip.decoder), limit);
    }
    return parse(base, bytes.transform(utf8.decoder));
  }

  try {
    return await read().timeout(timeout);
  } on LiveError {
    rethrow;
  } on TimeoutException {
    throw const LiveError('连接超时，请稍后重试。');
  } on Exception {
    throw const LiveError('读取失败，请检查网络、地址和 UTF-8 文件格式。');
  } finally {
    client.close(force: true);
  }
}

Future<LiveSource> loadLiveSource(LiveSource input) async {
  if (input.guide.isNotEmpty) liveUrl(input.guide);
  if (!input.playlist) return input.single();
  return _read(
    input.url,
    4,
    const Duration(seconds: 15),
    (uri, stream) async => parseM3u(input, uri, await stream.join()),
  );
}

Future<LiveGuide> loadLiveGuide(LiveSource source) => _read(
  source.guide,
  32,
  const Duration(seconds: 40),
  (_, stream) => parseXmltv(stream, source.channels, DateTime.now()),
);

/// The channel catalog has stream URLs. Keep it in the Android vault, separate
/// from small frequent writes made while surfing through channels.
class LiveVault {
  static const _vault = MethodChannel('living/vault');
  static const _sources = 'live.sources.v1';
  static const _saved = 'live.favorites.v1';
  static const _last = 'live.last.v1';

  static Future<String?> _readKey(String key) => _vault.invokeMethod<String>('read', key);
  static Future<void> _write(String key, String? value) {
    if (value == null) return _vault.invokeMethod<void>('delete', key);
    if (utf8.encode(value).length > 3 * 1024 * 1024) throw const LiveError('频道列表已满，请移除不常用的来源。');
    return _vault.invokeMethod<void>('write', {'key': key, 'value': value});
  }

  static Future<({List<LiveSource> sources, Set<String> saved, String? last})> read() async {
    final data = jsonDecode(await _readKey(_sources) ?? '[]') as List<dynamic>;
    final saved = jsonDecode(await _readKey(_saved) ?? '[]') as List<dynamic>;
    final last = await _readKey(_last);
    return (
      sources: data.cast<Map<String, dynamic>>().map(LiveSource.fromJson).toList(),
      saved: saved.cast<String>().toSet(),
      last: last,
    );
  }

  static Future<void> saveSources(List<LiveSource> sources) =>
      _write(_sources, sources.isEmpty ? null : jsonEncode(sources));
  static Future<void> saveFavorites(Set<String> ids) => _write(_saved, ids.isEmpty ? null : jsonEncode(ids.toList()));
  static Future<void> saveLast(String? id) => _write(_last, id);
}
