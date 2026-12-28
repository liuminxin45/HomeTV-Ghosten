import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/visual_feed.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';

// Optional local integration test. Use a public cache only. It creates a fresh
// simulated TV directory and never modifies the source or the installed app.
void main() {
  final root = Platform.environment['GHOSTEN_VISUAL_REPLAY'];
  if (root == null) return;
  test(
    'previous public records upgrade in bounded slices and survive an offline restart',
    () async {
      final temp = await Directory.systemTemp.createTemp('visual-replay-');
      addTearDown(() => temp.delete(recursive: true));
      File source(String name) => File('$root/$name');
      final index = jsonDecode(await source('index.json').readAsString()) as Map;
      final latest = Map<String, String>.from(index['records'] as Map);
      final old = <String, String>{};
      final wanted = <String, VodTitle>{};
      final images = <String, Map<String, String>>{};
      await for (final file in Directory(root).list()) {
        final name = file.uri.pathSegments.last;
        if (file is! File || !RegExp(r'^[a-f0-9]{64}\.json$').hasMatch(name)) continue;
        final row = jsonDecode(await file.readAsString()) as Map;
        final id = row['id'] as String;
        if (latest[id] != name) {
          if (latest.containsKey(id) && !old.containsKey(id)) {
            await file.copy('${temp.path}/$name');
            old[id] = name;
          }
          continue;
        }
        final title = row['title'] as String;
        final series = id.split('.')[2] == '2';
        wanted[id] = VodTitle(
          title,
          [VodEpisode(series ? '第1集' : '正片', 'https://example.org/1.mp4')],
          category: series ? '剧集' : '电影',
          year: row['year'] as String,
        );
        images[id] = Map<String, String>.from(row['images'] as Map);
      }
      expect(wanted.keys.toSet(), latest.keys.toSet());
      final tv = VisualFeed(directory: temp);
      await tv.restore(jsonEncode(old));
      int slices = 0;
      while (slices++ < 100) {
        final changed = await tv.sync((name, limit) => source(name).readAsBytes(), wanted, active: () => true);
        if (!changed) break;
      }
      final after = VisualFeed(directory: temp);
      await after.restore(tv.snapshot);
      final restored = jsonDecode(after.snapshot) as Map;
      final skipped = <String>[];
      for (final e in wanted.entries) {
        if (restored[e.key] != latest[e.key]) {
          skipped.add(e.value.name);
          continue;
        }
        final info = {'source.catalog': e.key, 'source.poster': e.key, 'poster': 'https://example.org/old.jpg'};
        after.apply(e.value, info);
        for (final asset in images[e.key]!.entries) {
          expect(info[asset.key], 'visual-cache:${asset.value}', reason: '${e.key} ${asset.key}');
        }
      }
      // ignore: avoid_print
      print('Replayed ${old.length} old, ${latest.length} current records in $slices slices');
      expect(skipped, isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
