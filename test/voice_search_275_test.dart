import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_search.dart';
import 'package:ghosten_player/pages_tv/living/cloud_dav.dart';
import 'package:ghosten_player/pages_tv/living/cloud_library.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/search.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/voice_research.dart';
import 'package:ghosten_player/pages_tv/living/voice_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Assets extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async =>
      key.startsWith('assets/living/') ? ByteData.sublistView(File(key).readAsBytesSync()) : rootBundle.load(key);
}

class _Catalog extends LivingLibrary {
  _Catalog(super.prefs);
  final local = <String>[];
  final series = Work.result(
    VodTitle(
      '远方来信',
      [VodEpisode('S01E01', 'first'), VodEpisode('S01E03', 'third'), VodEpisode('S02E01', 'next')],
      category: '剧集',
      id: 'letters',
    ),
  );

  @override
  List<Work> search(String query) {
    local.add(query);
    if (!kids && query == series.title) return [series];
    return super.search(query);
  }

  @override
  Work? resolve(Work item) => item.id == series.id ? series : super.resolve(item);
}

class _Probe implements SearchProvider<VodTitle> {
  _Probe(this.queries);
  final List<String> queries;

  @override
  Stream<SearchBatch<VodTitle>> search(String query, {required int page}) async* {
    queries.add(query);
    yield const SearchBatch([]);
  }

  @override
  void cancel() {}
}

/// The real page, local catalogue and search coordinator run as normal.
/// Only the microphone/agent boundary and public network are simulated.
class _Mic extends VoiceSession {
  _Mic(super.owner, super.active, super.event, super.tool, super.ended);
  @override
  Future<void> start() async {
    caption.value = '请说';
  }

  void heard(String text) => event('final', text);
  bool configure(String provider, {bool configured = true, bool allowed = true, String grant = 'paired'}) =>
      acceptCapabilities({
        'voiceProvider': provider,
        'voiceConfigured': configured,
        'voice275': configured && allowed,
        'grantRef': grant,
      }, 'paired');
  void message(Data data) => handleAgentLine(jsonEncode(data));
  void ready(String provider) => message({'type': 'ready', 'mode': 'duplex', 'provider': provider});
  Future<Data> play({String title = '', int index = 0, int season = 0, int episode = 0}) =>
      tool('play', {'title': title, 'index': index, 'season': season, 'episode': episode});
}

void main() {
  late _Catalog library;
  late List<_Mic> sessions;
  late List<String> queries;
  late List<(String, int?)> playback;

  Future<void> open(
    WidgetTester t, {
    bool children = false,
    bool offline = false,
    bool probe = false,
    FilmLookup? films,
  }) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    library = _Catalog(await SharedPreferences.getInstance());
    sessions = [];
    queries = [];
    playback = [];
    if (children) await library.switchMember('儿童');
    if (offline) await library.toggleNetwork();
    final engine = MediaSearch(
      movies: films ?? findPairedMovies,
      paired: (_) async => false,
      providers: [if (probe) () => _Probe(queries)],
    );
    await t.pumpWidget(
      DefaultAssetBundle(
        bundle: _Assets(),
        child: MaterialApp(
          home: ListenableBuilder(
            listenable: library,
            builder:
                (_, _) => SearchPage(
                  library: library,
                  engine: engine,
                  onOpen: (_) => fail('A voice action must not open an unrelated details route'),
                  onVoicePlay: (w, index) => playback.add((w.title, index)),
                  voiceFactory: (owner, active, event, tool, ended) {
                    final session = _Mic(owner, active, event, tool, ended);
                    sessions.add(session);
                    return session;
                  },
                ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tapMic(WidgetTester t) async {
    await t.tap(find.byIcon(TvIcons.mic_rounded));
    await t.pumpAndSettle();
  }

  testWidgets('the microphone explains controls without provider branding', (t) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(find.textContaining('长按菜单键说话，按返回结束'), findsOneWidget);
    expect(sessions, isEmpty);
  });

  testWidgets('Late reply, sound and audio_done after interrupt cannot replace new speech', (t) async {
    await open(t);
    await tapMic(t);
    final mic = sessions.last;
    expect(mic.configure('qwen'), isTrue);
    mic.ready('qwen');
    mic.message({'type': 'interrupt'});
    mic.message({'type': 'partial', 'text': '新的语音'});
    mic.message({'type': 'reply', 'text': '上一条回复'});
    expect(mic.caption.value, '新的语音');
    mic.message({'type': 'audio', 'pcm': 'AAA='});
    expect(mic.speaking, isFalse);
    mic.message({'type': 'audio_done'});
    mic.stop();
    await t.pumpAndSettle();
    expect(playback, isEmpty);
  });

  testWidgets('each session follows the PC provider and keeps the same search and interrupt semantics', (t) async {
    await open(t, probe: true);
    for (final (id, label) in [('qwen', '千问'), ('doubao', '豆包')]) {
      await tapMic(t);
      final mic = sessions.last;
      expect(mic.configure(id), isTrue);
      expect(mic.caption.value, '正在准备麦克风…');
      mic.ready(id);
      await t.pumpAndSettle();
      expect(find.text('请说'), findsOneWidget);
      expect(find.textContaining(label), findsNothing);
      mic.message({'type': 'reply', 'text': '我是$label'});
      expect(mic.caption.value, '我是语音助手');
      mic.message({'type': 'final', 'text': '搜索辛特尔'});
      await t.pumpAndSettle();
      expect(queries, ['辛特尔']);
      queries.clear();
      mic.message({'type': 'final', 'text': '播放第一个'});
      mic.message({'type': 'interrupt'});
      expect((await mic.play(index: 1))['status'], 'denied');
      expect(playback, isEmpty);
      mic.message({'type': 'final', 'text': '结束对话'});
      await t.pumpAndSettle();
      expect(find.byType(VoiceStrip), findsNothing);
    }
  });

  testWidgets('unknown, unconfigured, revoked or stale provider grants never enable the microphone', (t) async {
    await open(t, probe: true);
    for (final (configure, notice) in [
      ((_Mic mic) => mic.configure('other'), '请更新家庭电脑的语音服务'),
      ((_Mic mic) => mic.configure('qwen', configured: false), '请在家庭电脑配置语音服务'),
      ((_Mic mic) => mic.configure('doubao', configured: false), '请在家庭电脑配置语音服务'),
      ((_Mic mic) => mic.configure('qwen', allowed: false), '请检查电脑端的联网查名授权'),
      ((_Mic mic) => mic.configure('qwen', grant: 'old'), '请重新配对家庭电脑'),
    ]) {
      await tapMic(t);
      final mic = sessions.last;
      expect(configure(mic), isFalse);
      mic.ready('qwen');
      await t.pumpAndSettle();
      expect(find.byType(VoiceStrip), findsNothing);
      expect(find.text(notice), findsOneWidget);
    }
    expect(queries, isEmpty);
  });

  testWidgets('reject provider changes, duplicate or invalid handshakes and early messages', (t) async {
    await open(t, probe: true);
    for (final Data message in [
      {'type': 'ready', 'mode': 'duplex', 'provider': 'doubao'},
      {'type': 'ready', 'mode': 'duplex'},
      {'type': 'ready', 'mode': 'asr', 'provider': 'qwen'},
      {'type': 'final', 'text': '搜索辛特尔'},
      {'type': 'ready', 'mode': 'duplex', 'provider': 'qwen'},
    ]) {
      await tapMic(t);
      final mic = sessions.last;
      expect(mic.configure('qwen'), isTrue);
      if (message['provider'] == 'qwen' && message['mode'] == 'duplex') mic.ready('qwen');
      mic.message(message);
      mic.message({'type': 'final', 'text': '搜索辛特尔'});
      await t.pumpAndSettle();
      expect(find.byType(VoiceStrip), findsNothing);
      expect(queries, isEmpty);
    }
  });

  testWidgets('budget errors close both providers with keyboard access, no alternate session', (t) async {
    await open(t);
    for (final (id, code) in [('qwen', 'qwen-budget'), ('doubao', 'duplex-budget')]) {
      await tapMic(t);
      final mic = sessions.last;
      expect(mic.configure(id), isTrue);
      mic.message({'type': 'error', 'code': code});
      await t.pumpAndSettle();
      expect(find.byType(VoiceStrip), findsNothing);
      expect(find.textContaining('本月语音预算已用完'), findsOneWidget);
      expect(find.text('系统输入'), findsOneWidget);
    }
    expect(sessions, hasLength(2));
  });

  testWidgets('stable partial warms only the member index, final submits exactly once', (t) async {
    await open(t, probe: true);
    await tapMic(t);
    final mic = sessions.single;
    expect(find.byType(VoiceStrip), findsOneWidget);
    library.local.clear();
    mic.event('partial', '辛特尔');
    await t.pump(const Duration(milliseconds: 100));
    expect(library.local, contains('辛特尔'));
    expect(queries, isEmpty);
    expect(find.text('系统输入'), findsOneWidget);
    expect(find.text('晨雾'), findsOneWidget);
    expect((await mic.play(index: 1))['status'], 'denied');
    mic.heard('辛特尔。');
    await t.pumpAndSettle();
    expect(find.text('匹配影片'), findsOneWidget);
    expect(find.text('晨雾'), findsNothing);
    expect(queries, ['辛特尔']);
    await mic.tool('search', {'title': '辛特尔'});
    await t.pumpAndSettle();
    expect(queries, ['辛特尔']);
    expect(playback, isEmpty);
  });

  testWidgets('a question can replace a partial title, and a follow-up selects a visible recommendation', (t) async {
    final calls = <Data>[];
    await open(
      t,
      probe: true,
      films: (request, owner, active, stage) async {
        calls.add(request);
        return [
          for (final title in ['辛特尔', '大雄兔'])
            TitleHint.parse({
              'title': title,
              'type': 'movie',
              'year': title == '大雄兔' ? 2008 : 2010,
              'aliases': <String>[],
              'summary': '动画短片',
              'key': title == '大雄兔' ? 'short.bunny' : 'short.sintel',
            })!,
        ];
      },
    );
    await tapMic(t);
    final mic = sessions.single;
    mic.event('partial', '辛特尔');
    await t.pump(const Duration(milliseconds: 100));
    mic.heard('辛特尔的导演是谁？');
    await t.pumpAndSettle();
    expect(queries, isEmpty);
    expect((await mic.play(index: 1))['status'], 'denied');
    mic.heard('推荐两部动画片');
    await mic.tool('find_movie', {'mode': 'discover', 'terms': '动画', 'people': '', 'director': ''});
    await t.pumpAndSettle();
    expect(calls.single['query'], '推荐两部动画片');
    expect(queries, isEmpty);
    expect(find.text('大雄兔'), findsOneWidget);
    mic.heard('不要播放第二个');
    await t.pump();
    expect(playback, isEmpty);
    mic.heard('播放第二个');
    await t.pumpAndSettle();
    expect(queries, ['大雄兔']);
    expect(playback, [('大雄兔', null)]);
    expect(find.byType(VoiceStrip), findsNothing);
    expect(sessions, hasLength(1));
  });

  testWidgets('confirmed clues work without a model tool and refinements discard previous cards', (t) async {
    final calls = <Data>[];
    await open(
      t,
      probe: true,
      films: (input, owner, active, phase) async {
        calls.add(input);
        final first = calls.length == 1;
        return [
          TitleHint.parse({
            'key': first ? 'id.first' : 'id.second',
            'title': first ? '辛特尔' : '大雄兔',
            'type': 'movie',
            'year': first ? 2010 : 2008,
            'aliases': <String>[],
          })!,
        ];
      },
    );
    await tapMic(t);
    final mic = sessions.single;
    mic.heard('我想不起名字了，梦里套梦那个电影');
    await t.pump(const Duration(milliseconds: 460));
    await t.pumpAndSettle();
    expect(calls.single['mode'], 'clues');
    expect(find.text('辛特尔'), findsOneWidget);
    mic.heard('换一批');
    await t.pump(const Duration(milliseconds: 460));
    await t.pumpAndSettle();
    expect(calls.length, 2);
    expect(calls.last['exclude'], ['id.first']);
    expect(find.text('大雄兔'), findsOneWidget);
    expect(queries, isEmpty);
    expect(playback, isEmpty);
  });

  testWidgets('a stale index or a late network response cannot select or restore an old card', (t) async {
    final pending = Completer<List<TitleHint>>();
    late bool Function() current;
    await open(
      t,
      probe: true,
      films: (input, owner, active, phase) {
        current = active;
        phase('sources');
        return pending.future;
      },
    );
    await tapMic(t);
    final mic = sessions.single;
    mic.heard('推荐几部科幻电影');
    await t.pump(const Duration(milliseconds: 470));
    expect(current(), isTrue);
    mic.heard('播放第二个');
    expect((await mic.play(index: 2))['status'], 'denied');
    mic.heard('别查了');
    await t.pump();
    expect(current(), isFalse);
    pending.complete([
      TitleHint.parse({'title': '辛特尔', 'type': 'movie', 'year': 2010, 'aliases': <String>[]})!,
    ]);
    await t.pumpAndSettle();
    expect(find.text('辛特尔'), findsNothing);
    expect(queries, isEmpty);
    expect(playback, isEmpty);
  });

  testWidgets('explicit playback needs an unambiguous season and episode, never an adjacent slot', (t) async {
    await open(t);
    await tapMic(t);
    final mic = sessions.single;
    mic.heard('搜索远方来信');
    await t.pumpAndSettle();
    mic.heard('播放第一集');
    expect((await mic.play(index: 1, episode: 1))['status'], 'ambiguous');
    mic.heard('播放第一季第二集');
    expect((await mic.play(index: 1, season: 1, episode: 2))['status'], 'ambiguous');
    await t.pumpAndSettle();
    expect(find.textContaining('请手动选集'), findsOneWidget);
    mic.heard('播放第一季');
    expect((await mic.play(index: 1, season: 1))['status'], 'denied');
    expect(playback, isEmpty);
    mic.heard('播放远方来信第二季第一集');
    // The transcript already selected S02E01 and closed the microphone.
    expect((await mic.play(title: '远方来信', season: 2, episode: 1))['status'], 'stale');
    await t.pumpAndSettle();
    expect(playback, [('远方来信', 2)]);
    expect(find.byType(VoiceStrip), findsNothing);
  });

  testWidgets('back cancels a queued partial and drops late actions', (t) async {
    await open(t, probe: true);
    await tapMic(t);
    final mic = sessions.single;
    library.local.clear();
    mic.event('partial', '大雄兔');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byType(VoiceStrip), findsNothing);
    expect(find.byType(SearchPage), findsOneWidget);
    expect(library.local, isEmpty);
    mic.heard('搜索大雄兔');
    expect((await mic.play(index: 1))['status'], 'stale');
    await t.pumpAndSettle();
    expect(queries, isEmpty);
    expect(playback, isEmpty);
    await tapMic(t);
    mic.heard('搜索辛特尔');
    expect((await mic.play(index: 1))['status'], 'stale');
    await t.pumpAndSettle();
    expect(queries, isEmpty);
    expect(find.byType(VoiceStrip), findsOneWidget);
    sessions.last.heard('结束对话');
    await t.pumpAndSettle();
    expect(find.byType(VoiceStrip), findsNothing);
    expect(voiceResearch.speak, isNull);
  });

  for (final child in [true, false]) {
    testWidgets('voice is gated before capture for ${child ? 'children' : 'offline adults'}', (t) async {
      await open(t, children: child, offline: !child, probe: true);
      await tapMic(t);
      expect(sessions, isEmpty);
      expect(find.byType(VoiceStrip), findsNothing);
      expect(find.text(child ? '儿童档案不能使用云端语音' : '请先允许联网搜索'), findsOneWidget);
      expect(queries, isEmpty);
    });
  }

  testWidgets('private scope never forwards a voice request to public providers', (t) async {
    final bus = t.binding.defaultBinaryMessenger;
    const vault = MethodChannel('living/vault');
    String? snapshot;
    bus.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'write') snapshot = (call.arguments as Map<Object?, Object?>)['value']! as String;
      if (call.method == 'contains') return snapshot != null;
      if (call.method == 'read') return snapshot;
      return null;
    });
    addTearDown(() => bus.setMockMethodCallHandler(vault, null));
    await CloudLibrary(CloudAccount('https://vault.example.org/media/', 'user', 'demo'), const [
      CloudEntry('电影.mp4'),
    ]).save();
    await open(t, probe: true);
    await t.tap(find.byIcon(TvIcons.cloud_outlined));
    await t.pumpAndSettle();
    expect(find.text('搜索网盘'), findsOneWidget);
    await tapMic(t);
    expect(sessions, isEmpty);
    expect(find.text('请先返回公开搜索'), findsOneWidget);
    expect(queries, isEmpty);
  });

  testWidgets('revoking network access closes a live session before processing the next utterance', (t) async {
    await open(t, probe: true);
    await tapMic(t);
    final mic = sessions.single;
    await library.toggleNetwork();
    await t.pumpAndSettle();
    expect(find.byType(VoiceStrip), findsNothing);
    mic.heard('搜索大雄兔');
    expect((await mic.play(index: 1))['status'], 'stale');
    expect(queries, isEmpty);
    expect(playback, isEmpty);
  });

  testWidgets('research requires user intent, a safe question and current pairing', (t) async {
    final bus = t.binding.defaultBinaryMessenger;
    var checks = 0;
    bus.setMockMethodCallHandler(NamingIndex.storage, (call) async {
      if (call.method == 'pair') checks++;
      return null;
    });
    addTearDown(() => bus.setMockMethodCallHandler(NamingIndex.storage, null));
    await open(t);
    await tapMic(t);
    final mic = sessions.single;
    Future<Object?> request(String text) async => (await mic.tool('research', {'question': text}))['status'];
    const question = '远方来信什么时候首播';
    mic.heard('你好');
    expect(await request(question), 'denied');
    mic.heard('帮我查一下远方来信什么时候首播');
    expect(await request('https://example.org/'), 'denied');
    expect(checks, 0);
    mic.heard('帮我查一下远方来信什么时候首播');
    expect(await request(question), 'denied');
    expect(checks, 1);
    expect(voiceResearch.pending, isFalse);
    expect(voiceResearch.label, isNull);
    expect(playback, isEmpty);
  });
}
