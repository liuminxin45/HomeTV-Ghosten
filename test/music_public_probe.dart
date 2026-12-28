// Opt-in, no cookies, no audio, no media URL or lyric requests. No log of the
// temporary pairing value, playlist titles, track names or request bodies.
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/netease_music.dart';

void main() {
  test('Direct login yields a real QR and a waiting status without a browser or account', () async {
    final api = NetEaseCatalog.directProbe();
    addTearDown(api.close);
    final pair = await api.begin();
    addTearDown(pair.cancel);
    expect(pair.qrUrl?.startsWith('https://music.163.com/login?codekey='), isTrue);
    final result = await api.check(pair);
    expect(result.scanned, isFalse);
    expect(result.account, isNull);
    expect(pair.formReady, isTrue);
    expect(pair.confirmed, isFalse);
  });
  test('Anonymous identity and public metadata only on both account hosts', () async {
    final client = MusicHttp();
    addTearDown(client.close);
    Future<MusicMap> post(String path, Map<String, String> args) async {
      final res = await client.call(path, args, {});
      expect(res.data['code'], 200);
      return res.data;
    }

    final identity = await client.call('nuser/account/get', {}, {}, client: true);
    expect(identity.data['code'], 200);
    expect(identity.data['profile'], isNull);
    final publicLists = await client.call(
      'playlist/list',
      {'cat': '全部', 'order': 'hot', 'limit': '5', 'offset': '0'},
      {},
      client: true,
    );
    expect(MusicShelf.lists(publicLists.data['playlists']), isNotEmpty);
    final r = await post('playlist/list', {'cat': '全部', 'order': 'hot', 'limit': '5', 'offset': '0'});
    final lists = MusicShelf.lists(r['playlists']);
    expect(lists, isNotEmpty);
    expect(lists.first.cover, isNotNull);
    final p = await post('v6/playlist/detail', {'id': lists.first.id.substring(1), 'n': '1', 's': '0'});
    final ids =
        ((p['playlist'] as MusicMap)['trackIds'] as List).cast<MusicMap>().take(10).map((e) => e['id'] as int).toList();
    expect(ids, isNotEmpty);
    final d = await post('v3/song/detail', {'c': '[${ids.map((id) => '{"id":$id}').join(',')}]'});
    expect(NetEaseCatalog.authorized(d, ids), isNotEmpty);
    expect((await post('nuser/account/get', {}))['profile'], isNull);
  });
}
