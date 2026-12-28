import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_client.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/quark_api.dart';
import 'package:ghosten_player/pages_tv/living/quark_store.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/watch_hub.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Library extends LivingLibrary {
  _Library(super.prefs);
  int refreshed = 0;
  @override
  Future<void> refreshPublic({SearchSession<Work>? search, Work? preview, bool Function()? active}) async {
    if (active?.call() ?? false) refreshed++;
  }
}

// Override just the simulated client's network. All endpoints are loopback.
class _Simulated extends HttpOverrides {
  _Simulated(this.port);
  final int port;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Loopback(super.createHttpClient(context), port);
}

class _Loopback implements HttpClient {
  _Loopback(this.client, this.port);
  final HttpClient client;
  final int port;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      client.openUrl(method, url.replace(scheme: 'http', host: '127.0.0.1', port: port));
  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;
  @override
  void close({bool force = false}) => client.close(force: force);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('movie match requires a complete title and rejects sequels, unrelated parents and episodes', () {
    const movie = FollowEpisode('长安夜雪', 2026, 0, 0, save: true, work: 'demo');
    bool accepts(String name, [List<String> dirs = const [], FollowEpisode item = movie]) =>
        item.matches(dirs, QuarkItem('f', name, folder: false, size: 2000000000));
    for (final name in ['长安夜雪.mp4', '《长安夜雪》（2026）.4K.国语中字.mkv', '长安夜雪.2026.1080p.WEB-DL.H264.AAC.mkv']) {
      expect(accepts(name), isTrue, reason: name);
    }
    expect(accepts('正片.4K.mkv', ['长安夜雪 2026', '高清']), isTrue);
    for (final name in [
      '长安夜雪2.mp4',
      '长安夜雪 2 2026.mp4',
      '长安夜雪 第二部.mkv',
      '长安夜雪 前传.mp4',
      '长安夜雪 S01E01.mp4',
      '长安夜雪 2025.mp4',
      '长安夜雪 剪辑.mp4',
      '长安夜雪 花絮.mp4',
      '长安夜雪 第1集.mp4',
      '长安夜雪 1.mp4',
      '长安夜雪.mp4.zip',
      '别的片名.mp4',
      '2.mp4',
      '01.mp4',
      '正片2.mp4',
      '花絮.4K.mp4',
    ]) {
      expect(accepts(name, ['长安夜雪']), isFalse, reason: name);
    }
    expect(accepts('正片.mkv'), isFalse);
    expect(accepts('长安夜雪.mp4', ['长安夜雪 2']), isFalse);
    expect(accepts('长安夜雪.mp4', ['长安夜雪 2025']), isFalse);
    expect(accepts('长安夜雪.mp4', ['另一部影片']), isFalse);
    expect(accepts('长安夜雪.mp4', ['长安夜雪 合集']), isFalse);
    expect(accepts('长安夜雪2 2026.mp4', [], const FollowEpisode('长安夜雪2', 2026, 0, 0, save: true, work: 'demo')), isTrue);
    for (final pair in [(0, 2), (1, 0), (-1, 0)]) {
      expect(
        accepts('长安夜雪.mp4', [], FollowEpisode('长安夜雪', 2026, pair.$1, pair.$2, save: false, work: 'demo')),
        isFalse,
      );
    }
  });

  for (final mode in ['matched', 'omitted', 'different', 'unrelated', 'renamed', 'unavailable', 'voice', 'rebound']) {
    test('paired movie import opens only an indexed file and read-only never replays an older save ($mode)', () async {
      final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      const channel = MethodChannel('living/vault');
      final vault = <String, String>{};
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'write':
            final p = call.arguments as Map<Object?, Object?>;
            vault[p['key']! as String] = p['value']! as String;
          case 'read':
            return vault[call.arguments];
          case 'delete':
            vault.remove(call.arguments);
          default:
            throw UnsupportedError(call.method);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final fromVoice = mode == 'voice' || mode == 'rebound';
      final member = fromVoice ? '家庭' : '大人';
      await QuarkStore(member).bind('test', '测试盘', '__puus=synthetic');
      const title = '长安夜雪';
      const filename = '长安夜雪 2026 4K.mkv';
      var saves = 0, opens = 0, checks = 0;
      final ack = Completer<String>();
      Data? requested;
      var starts = 0;
      final jobId = 'b' * 32;
      var created = false;
      var correct = true;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final handler = server.listen((request) async {
        try {
          final parent = request.uri.queryParameters['pdir_fid'];
          final body =
              request.method == 'POST'
                  ? jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, dynamic>
                  : <String, dynamic>{};
          void respond(Object data, [int? count]) {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'code': 0,
                'data': data,
                if (count != null) 'metadata': {'_total': count},
              }),
            );
          }

          Map<String, dynamic> row(String id, String name, {bool folder = false}) => {
            'fid': id,
            'file_name': name,
            'dir': folder,
            'file_type': folder ? 0 : 1,
            'size': 2000000000,
            'share_fid_token': 'key-$id',
          };
          void listing(List<Map<String, dynamic>> rows) => respond({'list': rows}, rows.length);
          void reply(Data value) {
            request.response.headers.contentType = ContentType.json;
            request.response.write(jsonEncode(value));
          }

          switch (request.uri.path) {
            case '/v1/capabilities':
              reply({'grantRef': 'test', 'movies35': true, 'rescue29': true, 'importShares': true});
            case '/v1/cache/profile':
              request.response.statusCode = 404;
            case '/v1/rescue/start':
              starts++;
              requested = body;
              expect(body.keys.toSet(), {'title', 'year', 'season', 'episode', 'save', 'ref'});
              expect(body['save'], isTrue);
              expect(body['title'], title);
              expect(body['ref'], matches(RegExp(r'^w_[0-9a-f]{32}$')));
              reply({'status': 'pending', 'id': jobId});
            case '/v1/rescue/poll':
              expect(body['id'], jobId);
              if (mode == 'rebound') await QuarkStore(member).bind('test', '测试盘', '__puus=new');
              reply({
                'id': jobId,
                'status': 'candidate',
                'task': {...requested!, 'id': 'e' * 64, 'kind': 'rescue', 'code': 'abc012345678', 'passcode': 'ABCD'},
              });
            case '/v1/rescue/ack':
              if (!ack.isCompleted) ack.complete(body['status'] as String);
              reply({'id': jobId, 'status': body['status']});
            case '/1/clouddrive/file/sort':
              if (parent == '0') {
                listing([row('share', '来自：分享', folder: true)]);
              } else if (parent == 'share') {
                listing([if (created) row('folder', title, folder: true)]);
              } else {
                expect(parent, 'folder');
                listing([
                  row('local', {'unrelated', 'renamed'}.contains(mode) ? '不同片名.mp4' : filename),
                ]);
              }
            case '/1/clouddrive/share/sharepage/token':
              checks++;
              respond({'stoken': 'share-token'});
            case '/1/clouddrive/share/sharepage/detail':
              listing([row('wrong', '长安夜雪2.mkv'), if (correct) row('wanted', filename)]);
            case '/1/clouddrive/file':
              expect(body['pdir_fid'], 'share');
              expect(body['file_name'], title);
              created = true;
              respond({'fid': 'folder'});
            case '/1/clouddrive/share/sharepage/save':
              expect(body['to_pdir_fid'], 'folder');
              expect(body['fid_list'], ['wanted']);
              expect(body['fid_token_list'], ['key-wanted']);
              expect(body['pdir_save_all'], isFalse);
              saves++;
              respond({'task_id': 'mock-task'});
            case '/1/clouddrive/task':
              respond({
                'status': 2,
                'save_as': {
                  if (!{'omitted', 'unrelated'}.contains(mode))
                    'save_as_top_fids': [if (mode == 'different') 'other' else 'local'],
                },
              });
            case '/1/clouddrive/file/download':
              opens++;
              expect(body['fids'], ['local']);
              respond([
                {'download_url': 'https://download.example.quark.cn/movie.mkv'},
              ]);
            case '/movie.mkv':
              request.response.statusCode = mode == 'unavailable' ? 403 : 206;
              request.response.headers.set('content-range', 'bytes 0-0/4096');
              request.response.headers.contentType = ContentType('video', 'mp4');
              request.response.add([1]);
            case '/1/clouddrive/file/v2/play':
              respond({'video_list': []});
            default:
              fail('Unexpected method');
          }
        } finally {
          await request.response.close();
        }
      });
      try {
        await HttpOverrides.runWithHttpOverrides(() async {
          if (fromVoice) {
            SharedPreferences.setMockInitialValues({});
            final lib = _Library(await SharedPreferences.getInstance());
            final hub = WatchHub.forTest(
              lib,
              (_) => AgentTransport.forTest(HttpClient(), name: '127.0.0.1', port: server.port),
            );
            messenger.setMockMethodCallHandler(
              NamingIndex.storage,
              (call) async => call.method == 'pair' ? jsonEncode({'owner': member, 'grantRef': 'test'}) : null,
            );
            try {
              final session = await hub.voiceSaves.destination('test');
              expect(session, isNotNull);
              final submitted = await hub.voiceSaves.submit(session!, title, 2026, 0, 0, () => true);
              expect(submitted, contains('正在找片'));
              expect(
                await ack.future.timeout(const Duration(seconds: 10)),
                mode == 'voice' ? 'indexed' : 'account_unavailable',
              );
              for (var retry = 0; retry < 120; retry++) {
                if (!(await hub.voiceSaves.recent()).contains('正在找片')) break;
                await Future<void>.delayed(const Duration(milliseconds: 20));
              }
              expect(await hub.voiceSaves.recent(), contains(mode == 'voice' ? '已保存到夸克' : '夸克账号已变更'));
              if (mode == 'voice') {
                final file = (await QuarkIndex.read(member, ownedOnly: true)).single;
                expect(file.hintTitle, title);
                await hub.voiceSaves.submit(session, title, 2026, 0, 0, () => true);
              }
              expect((starts, saves), (1, mode == 'voice' ? 1 : 0));
              expect(vault.toString(), isNot(contains('abc012345678')));
              expect(vault.toString(), isNot(contains('share-token')));
              return;
            } finally {
              hub.unmount();
              lib.dispose();
              messenger.setMockMethodCallHandler(NamingIndex.storage, null);
            }
          }
          Future<Map<String, dynamic>> submit(bool save) => QuarkIndex.importFollow(member, {
            'kind': 'rescue',
            'save': save,
            'ref': 'w_${'a' * 32}',
            'title': title,
            'year': 2026,
            'season': 0,
            'episode': 0,
            'code': save ? 'abc012345678' : 'abc012345679',
            'passcode': 'ABCD',
          }, active: () => true);
          final result = await submit(true);
          if ({'matched', 'omitted'}.contains(mode)) {
            expect(result['status'], 'indexed');
            final file = (await QuarkIndex.read(member, ownedOnly: true)).single;
            expect(result['localProof'], sha256.convert(utf8.encode('private:${file.key}')).toString());
            expect(file.hintTitle, title);
          } else {
            expect(result['status'], 'saved_unverified');
            expect(result.containsKey('localProof'), isFalse);
          }
          expect(opens, {'different', 'unrelated', 'renamed'}.contains(mode) ? 0 : 1);
          expect((await submit(true))['status'], 'duplicate');
          expect((await submit(false))['status'], 'verified');
          correct = false;
          expect((await submit(false))['status'], 'no_episode');
          expect((saves, checks), (1, 3));
          expect(vault.toString(), isNot(contains('share-token')));
          expect(vault.toString(), isNot(contains('abc012345678')));
        }, _Simulated(server.port));
      } finally {
        await server.close(force: true);
        await handler.cancel();
      }
    });
  }
}
