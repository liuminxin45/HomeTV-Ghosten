import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/search_titles.dart';
import 'package:ghosten_player/pages_tv/living/vod_discovery.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

class _Network extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!const bool.fromEnvironment('LIVE_BOX_LATENCY')) return;
  test('manual public TVBox query timing, no account or playback access', () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final config = File('docs/living/v132/three-sites.json').readAsStringSync();
      final sites = (await VodBox.searchSubscription(config)).sources;
      expect(sites.map((s) => s.origin).toSet(), {'360zy.com', 'www.huyaapi.com', 'hhzyapi.com'});
      for (final query in ['ZHZ', '甄嬛传', 'ZHZ']) {
        final clock = Stopwatch()..start();
        int? first, exact, dictionary;
        final provider = TvBoxProvider(
          sites,
          resolve: (q) async {
            final terms = await searchTitles(q);
            dictionary = clock.elapsedMilliseconds;
            stdout.writeln('public expansions $terms');
            return terms;
          },
        );
        var failed = 0, completed = 0, lines = 0;
        await for (final batch in provider.search(query, page: 1)) {
          if (batch.items.isNotEmpty) first ??= clock.elapsedMilliseconds;
          final matching = batch.items.where((t) => t.year == '2011' && t.series && VodBox.matchesName(t, '甄嬛传'));
          if (matching.isNotEmpty) {
            exact ??= clock.elapsedMilliseconds;
            lines = matching.first.origins.length;
          }
          failed = batch.failed;
          completed = batch.completed;
        }
        stdout.writeln(
          '$query ms dict=$dictionary first=$first exact=$exact end=${clock.elapsedMilliseconds} sites=$completed failed=$failed origins=$lines',
        );
        expect(completed, sites.length);
        expect(failed, lessThan(sites.length));
        expect(exact, isNotNull);
      }
    }, _Network());
  }, timeout: const Timeout(Duration(seconds: 95)));
}
