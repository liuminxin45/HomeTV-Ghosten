// Opt-in: anonymous public API and CDN metadata only. Never logs credentials,
// resolves a music item, plays media or changes the account.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/media_stream.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';

void main() {
  test(
    'Public discovery, multi-part tutorial, CDN headers and anonymous QR polling',
    () async {
      final api = BiliVideo();
      addTearDown(api.close);
      final qr = await api.login();
      expect(await api.poll(qr), isNull);
      qr.cancel();
      debugPrint('QR and waiting');
      for (final lane in [VideoLane.featured, VideoLane.popular]) {
        final batch = await api.load(lane, null);
        expect(batch.posts.length, greaterThan(3));
        expect(batch.posts.first.cover, startsWith('https://'));
        debugPrint('$lane ${batch.posts.length}');
      }
      final results = await api.load(VideoLane.search, null, query: 'flutter');
      expect(results.posts, isNotEmpty);
      debugPrint('search ${results.posts.length}');
      final multi = results.posts.firstWhere((e) => e.seconds > 3600);
      final single = results.posts.firstWhere((e) => e.seconds > 60 && e.seconds < 1500);
      for (final post in [single, multi]) {
        final full = await api.detail(post, null);
        debugPrint('parts ${full.parts.length}');
        expect(full.parts, isNotEmpty);
        if (post == multi) expect(full.parts.length, greaterThan(1));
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
      final related = await api.load(VideoLane.related, null, post: single);
      debugPrint('related ${related.posts.length}');
      expect(related.posts, isNotEmpty);
      final by = await api.load(VideoLane.creator, null, author: single.author);
      debugPrint('creator ${by.posts.length}');
      expect(by.posts, isNotEmpty);
      expect(by.posts, everyElement(isA<VideoPost>().having((p) => p.author.id, 'author', single.author.id)));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
