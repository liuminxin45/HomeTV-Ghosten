// Explicit anonymous test for the community catalog. No QR, credentials,
// stream URLs, media segments or account access. Do not schedule.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';

Future<bool> _timeline(HttpClient client, Uri entry) async {
  var page = entry;
  for (int depth = 0; depth <= 1; depth++) {
    final req = await client.getUrl(page);
    req.followRedirects = false;
    final reply = await req.close().timeout(const Duration(seconds: 9));
    if (reply.statusCode != 200) {
      await reply.listen(null).cancel();
      return false;
    }
    final lines = await reply
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .take(32000)
        .toList()
        .timeout(const Duration(seconds: 10));
    if (lines.isEmpty || lines.first.trim() != '#EXTM3U') return false;
    if (lines.contains('#EXT-X-ENDLIST') && lines.any((l) => l.startsWith('#EXTINF:'))) return true;
    if (!lines.any((l) => l.startsWith('#EXT-X-STREAM-INF:'))) return false;
    final path = lines.firstWhere((l) => l.isNotEmpty && !l.startsWith('#'), orElse: () => '');
    if (path.isEmpty) return false;
    page = entry.resolve(path);
    if (page.scheme != 'https' ||
        page.authority != entry.authority ||
        page.hasFragment ||
        !page.path.endsWith('.m3u8')) {
      return false;
    }
  }
  return false;
}

void main() {
  test('Community index + subscribed feeds + VOD playlist, no official client', () async {
    final api = HongGuoVideo(
      catalog: () => File(HongGuoVideo.asset).readAsString(),
      enabled: () => HongGuoVideo.stations,
    );
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    addTearDown(api.close);
    addTearDown(() => client.close(force: true));
    for (final lane in [VideoLane.featured, VideoLane.popular, VideoLane.comics, VideoLane.liveDrama]) {
      final page = await api.load(lane, null);
      expect(page.posts.length, greaterThanOrEqualTo(5));
      int valid = 0;
      for (final post in page.posts.take(4)) {
        expect(post.cover.isNotEmpty, isTrue);
        try {
          final full = await api.detail(post, null);
          expect(full.parts, isNotEmpty);
          expect(full.available, full.parts.length);
          final cut = await api.resolve(full, full.parts.first, null, 80);
          for (final item in cut.urls) {
            try {
              if (await _timeline(client, Uri.parse(item))) {
                valid++;
                break;
              }
            } on Exception {
              continue;
            }
          }
          if (valid >= 1) break;
        } on VideoError {
          continue;
        }
      }
      expect(valid, greaterThan(0), reason: 'no usable VOD timeline for ${lane.name}');
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
