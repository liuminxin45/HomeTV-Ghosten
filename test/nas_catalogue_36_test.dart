import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/lan_cache.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart' show Data;

void main() {
  test('legacy pinned media endpoint does not imply catalogue access', () {
    final cache = LanCache.openEdition('localhost', 0, 'fixture', HttpClient());
    addTearDown(cache.dispose);
    expect(cache.hasCatalogue, isFalse);
    expect(() => cache.catalogue(), throwsFormatException);
  });
  final file = Platform.environment['LIVING36_READONLY_PROFILE'];
  if (file == null) return;
  test('pinned Dart client reads only the NAS public mirror with no PC calls', () async {
    final cfg = jsonDecode(await File(file).readAsString()) as Data;
    final key =
        Hmac(
          sha256,
          utf8.encode(cfg['token'] as String),
        ).convert(utf8.encode('ghosten/public-catalogue/read/1')).toString();
    final cache = LanCache({...cfg, 'catalogueKey': key});
    addTearDown(cache.dispose);
    final result = await cache.catalogue();
    expect(result['v'], 1);
    expect((result['items'] as List).length, inInclusiveRange(8, 100));
    expect(
      (result['items'] as List).whereType<Data>().every((r) => !r.containsKey('routes') && !r.containsKey('url')),
      isTrue,
    );
  });
}
