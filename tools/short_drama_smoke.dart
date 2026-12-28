// Read only. Run explicitly with the living flavor, never in widget tests.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/short_drama.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

void main() {
  test('Approved public short drama search, no credentials or playback', () async {
    final stations =
        (await VodBox.searchSubscription(await File('docs/living/v132/three-sites.json').readAsString())).sources;
    expect(stations.length, 3);
    expect(stations.every((s) => s.searchOnly && s.searchable && s.cms), isTrue);
    var count = 0;
    for (final ed in shortPremieres) {
      final watch = Stopwatch()..start();
      final item = await DramaLookup().find(ed, stations, episode: ed.poster == 1 ? 25 : 0);
      if (item != null) count++;
      stdout.writeln('sample=${ed.poster} slots=${item?.episodes.length ?? 0} elapsed=${watch.elapsedMilliseconds} ms');
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    expect(count, shortPremieres.length);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
