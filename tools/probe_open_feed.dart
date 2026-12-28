// Run with dart run tools/probe_open_feed.dart > feed-probe.json
// Fetch only the catalogue, bounded first byte range and first HLS media range.
// This measures network responses from this host, not Android/Media3 decoding.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ghosten_player/pages_tv/living/open_feed.dart';

typedef _Record = Map<String, dynamic>;

Future<Uint8List> _read(HttpClient client, Uri uri, {bool range = false}) async {
  final req = await client.getUrl(uri);
  req.followRedirects = false;
  if (range) {
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-8191');
    req.headers.set(HttpHeaders.userAgentHeader, 'AndroidXMedia3/1.6.1 (Linux;Android 14)');
  } else {
    req.headers.set(HttpHeaders.acceptHeader, 'application/json,application/vnd.apple.mpegurl,*/*');
  }
  final response = await req.close();
  final max = range ? 8192 : 2 * 1024 * 1024;
  if (response.statusCode != (range ? 206 : 200)) throw HttpException('HTTP ${response.statusCode}');
  final data = BytesBuilder(copy: false);
  await for (final chunk in response) {
    if (chunk.length + data.length > max) throw const HttpException('too many bytes');
    data.add(chunk);
  }
  return data.takeBytes();
}

Future<String> _probe(HttpClient client, Uri url) async {
  var current = url;
  if (url.path.endsWith('.m3u8')) {
    for (var level = 0; level < 2; level++) {
      final body = utf8.decode(await _read(client, current));
      if (!body.startsWith('#EXTM3U')) throw const FormatException('Not HLS');
      final path = body.split('\n').map((line) => line.trim()).firstWhere((s) => s.isNotEmpty && !s.startsWith('#'));
      final nested = current.resolve(path);
      if (nested.origin != url.origin || nested.userInfo.isNotEmpty) throw const FormatException('External HLS ref');
      current = nested;
      if (!current.path.endsWith('.m3u8')) break;
    }
  }
  final data = await _read(client, current, range: true);
  if (data.length < 128) throw const FormatException('Truncated');
  final box = latin1.decode(data.sublist(4, 8));
  if (url == current && box == 'ftyp') return '206 MP4';
  if (url != current && const {'styp', 'moof', 'ftyp', 'sidx', 'mdat'}.contains(box)) return '200 HLS + 206 fMP4';
  if (url != current && data.length > 188 && data[0] == 0x47 && data[188] == 0x47) return '200 HLS + 206 TS';
  throw const FormatException('Unknown header');
}

Future<void> main() async {
  final results = <_Record>[];
  final queue = <Future<void> Function()>[];
  final client =
      HttpClient()
        ..connectionTimeout = const Duration(seconds: 7)
        ..maxConnectionsPerHost = 3;
  try {
    for (final source in openFeeds.entries) {
      final rows = <_Record>[];
      final result = <String, Object>{'name': source.key, 'address': source.value, 'checks': rows};
      results.add(result);
      try {
        final bytes = await _read(client, Uri.parse(source.value)).timeout(const Duration(seconds: 15));
        final doc = jsonDecode(normalizeOpenFeed(utf8.decode(bytes), source.value)) as _Record;
        final titles = (doc['titles'] as List<dynamic>).cast<_Record>();
        result.addAll({'bytes': bytes.length, 'titles': titles.length});
        for (final title in titles) {
          final routes = [title, ...(title['alternatives'] as List<dynamic>? ?? []).cast<_Record>()];
          for (final route in routes) {
            final uri = Uri.parse(route['url'] as String);
            final item = <String, Object>{'title': title['name'] as String, 'url': uri.toString()};
            rows.add(item);
            queue.add(() async {
              try {
                item['result'] = await _probe(client, uri).timeout(const Duration(seconds: 15));
              } on Object catch (e) {
                item['error'] = e.toString();
                exitCode = 1;
              }
            });
          }
        }
      } on Object catch (e) {
        result['error'] = e.toString();
        exitCode = 1;
      }
    }
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        await queue.removeAt(0)();
      }
    }

    // Keep workers within the active connection limit. A queued fourth
    // request could otherwise expire while earlier workers reused sockets.
    await Future.wait(List.generate(3, (_) => worker()));
  } finally {
    client.close(force: true);
  }
  final report = const JsonEncoder.withIndent('  ').convert(results);
  stdout.add(utf8.encode('$report\n'));
  await stdout.flush();
}
