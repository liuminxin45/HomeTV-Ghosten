// Opt-in, silent probe only. No video decoder, account or user feed.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/vod_quality.dart';

void main() {
  test('public HLS prefix probe reaches a media segment', () async {
    const paths = ['x36xhzz.m3u8', 'url_6/193039199_mp4_h264_aac_hq_7.m3u8'];
    final results = <Map<String, Object?>>[];
    for (final name in paths) {
      final probe = VodHttpProbe();
      var playlists = 0;
      probe.onPlaylist = (_) => playlists++;
      try {
        final uri = Uri.https('test-streams.mux.dev', '/x36xhzz/$name');
        final result = await probe.sample(uri).timeout(const Duration(seconds: 10));
        results.add({
          'playlists': playlists,
          'first_ms': result?.firstByteMs,
          'media_ms': result?.mediaMs,
          'prefix_kbps': result?.prefixKbps,
        });
      } on Object catch (error) {
        results.add({'playlists': playlists, 'error': error.runtimeType.toString()});
      } finally {
        probe.cancel();
      }
    }
    // ignore: avoid_print
    print('HLS_PROBE ${jsonEncode(results)}');
    expect(results.map((r) => r['playlists']), [2, 1]);
    for (final r in results) {
      expect(r['media_ms'], isA<int>());
      if (r['prefix_kbps'] != null) expect(r['prefix_kbps'], greaterThan(0));
    }
    // Single-packet downloads deliberately have no throughput estimate.
    expect(results.any((r) => r['prefix_kbps'] is int), isTrue, reason: 'No usable rate sample on either stream');
  });
}
