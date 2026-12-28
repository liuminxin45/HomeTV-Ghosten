// Opt-in: anonymous public API and CDN metadata only. Never logs credentials,
// resolves a music item, plays media or changes the account.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/media_stream.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';

class _Live extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = _Live();
  test('Public AI stories, real episodes and anonymous HEAD', () async {
    final api = BiliVideo();
    addTearDown(api.close);
    final seeds = await AiShorts.starter();
    debugPrint('seeds ${seeds.length}');
    // Starters expire as the package ages. Verify freshness against the
    // active clock without requiring an expired promotional card.
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    expect(seeds.every((v) => v.published <= now && now - v.published <= 90 * 86400), isTrue);
    final hot = await AiShorts.discover(api, newest: false);
    final latest = await AiShorts.discover(api, newest: true);
    for (final batch in [hot, latest]) {
      debugPrint(
        'catalog ${batch.posts.length} new IDs ${batch.posts.where((p) => !seeds.any((v) => p.key == v.key)).length}',
      );
      expect(
        batch.posts.any((p) => !seeds.any((v) => p.key == v.key)),
        isTrue,
        reason: 'Live discovery did not add any current posts',
      );
      expect(batch.posts, isNotEmpty);
    }
    VideoPost? candidate;
    for (final p in AiShorts.unique([...hot.posts.take(4), ...latest.posts.take(4)])) {
      try {
        final detail = await api.detail(p, null);
        if (detail.siblings.length > 1) {
          candidate = detail;
          break;
        }
      } on VideoError catch (e) {
        if (e == VideoError.blocked || e == VideoError.offline) rethrow;
      }
    }
    expect(candidate, isNotNull, reason: 'No multi-post section among the sampled public titles');
    final series = candidate!;
    debugPrint('collection ${series.siblings.length}');
    expect(series.siblings.length, greaterThan(1));
    for (final post in [series, series.siblings.firstWhere((v) => v.id != series.id)]) {
      final full = await api.detail(post, null);
      expect(full.parts, isNotEmpty);
      debugPrint('verified detail, ${full.parts.length} parts');
      for (final part in full.parts.take(2)) {
        final stream = await api.resolve(full, part, null, 64);
        expect(stream.headers.containsKey('Cookie'), isFalse);
        bool ready = false;
        for (final (edge, url) in stream.urls.take(3).indexed) {
          final c = HttpClient();
          try {
            final r = await requestCloudMedia(
              c,
              Uri.parse(url),
              stream.headers,
              method: 'HEAD',
            ).timeout(const Duration(seconds: 10));
            await r.drain<void>().timeout(const Duration(seconds: 3));
            debugPrint('CDN ${edge + 1}/${stream.urls.length} HEAD ${r.statusCode} quality ${stream.level}');
            if (r.statusCode == 200 || r.statusCode == 206) {
              ready = true;
              break;
            }
          } catch (e) {
            if (e is! IOException && e is! TimeoutException) rethrow;
            debugPrint('CDN ${edge + 1}/${stream.urls.length} ${e.runtimeType}');
          } finally {
            c.close(force: true);
          }
          api.reportEdgeFailure(url);
        }
        expect(ready, isTrue, reason: 'No working CDN in the player retry budget');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
