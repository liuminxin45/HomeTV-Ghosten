import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_search.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart' show TvLift;
import 'package:ghosten_player/pages_tv/living/naming_index.dart' show Data;
import 'package:ghosten_player/pages_tv/living/search.dart';
import 'package:ghosten_player/pages_tv/living/search_provider.dart';
import 'package:ghosten_player/pages_tv/living/title_choices.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/voice_overlay.dart';
import 'package:ghosten_player/pages_tv/living/voice_session.dart';
import 'package:ghosten_player/pages_tv/living/voice_surface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Slow implements SearchProvider<VodTitle> {
  final stream = StreamController<SearchBatch<VodTitle>>();
  final queries = <String>[];
  @override
  Stream<SearchBatch<VodTitle>> search(String query, {required int page}) {
    queries.add(query);
    return stream.stream;
  }

  @override
  void cancel() {
    unawaited(stream.close());
  }
}

class _Shelf extends LivingLibrary {
  _Shelf(super.prefs);
  final series = Work.result(
    VodTitle(
      '远方来信',
      [
        VodEpisode('S01E01', 'first'),
        VodEpisode('S01E03', 'third', position: 187000, duration: 2700000),
        VodEpisode('S02E01', 'second-season'),
      ],
      id: 'letters',
      last: 1,
      description: '一封寄往雪山的信改变了邮递员的生活。',
      info: const {'director': '林安', 'genres': '冒险'},
    ),
  );
  final sameGenre = Work.result(VodTitle('高原回声', [VodEpisode('正片', 'film1')], id: 'echo', category: '冒险'));
  final sameDirector = Work.result(
    VodTitle(
      '穿越云海',
      [VodEpisode('正片', 'film2')],
      id: 'cloud',
      description: '一群飞行员尝试飞越云海。',
      info: const {'director': '林安'},
    ),
  );
  final sameName = Work.result(VodTitle('远方来信', [VodEpisode('正片', 'other')], id: 'other', category: '冒险'));
  final unrelated = Work.result(VodTitle('厨房日记', [VodEpisode('正片', 'food')], id: 'food', category: '美食'));
  final private = const Work.private('个人视频', '/private/video', '', 9);

  @override
  List<Work> get shelfWorks => [series, sameGenre, sameName, unrelated, sameDirector, private, town];

  final town = Work.result(VodTitle('聪明镇', [VodEpisode('第1集', 'one')], id: 'town'));
  bool collision = false;
  @override
  List<Work> get recent => [series, private];

  @override
  List<Work> search(String query) => switch (query) {
    '远方来信' => [series, if (collision) sameName],
    '聪明镇' || 'cmz' => [town],
    _ => super.search(query),
  };

  @override
  Work? resolve(Work item) => shelfWorks.where((w) => w.id == item.id).firstOrNull;
}

class _Mic extends VoiceSession {
  _Mic(super.owner, super.active, super.event, super.tool, super.ended);
  int local = 0;
  @override
  Future<void> start() async => caption.value = '请说';
  @override
  void localResponse() {
    local++;
    super.localResponse();
  }

  @override
  void say(String value) => fail('Local screen content must never be read back through a provider.');
  Future<Data> cloudPlay(String title) => tool('play', {'title': title, 'index': 0, 'season': 0, 'episode': 0});
}

void main() {
  late _Shelf library;
  late _Mic mic;
  late List<Work> visible;
  late List<(String, int?)> playback;

  Future<void> open(WidgetTester t, {bool detail = false, _Slow? slow, ValueChanged<Work>? detailOpened}) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    library = _Shelf(await SharedPreferences.getInstance());
    visible = [library.sameGenre, library.series];
    playback = [];
    await t.pumpWidget(
      MaterialApp(
        home: SearchPage(
          library: library,
          engine: MediaSearch(paired: (_) async => false, providers: [if (slow != null) () => slow]),
          overlay: VoiceTarget(
            work: library.series,
            items: visible,
            episodeIndex: detail ? 1 : null,
            synopsis: detail ? '当前详情页的简介' : null,
            progress: detail ? '当前详情页的进度' : null,
          ),
          onOpen: detailOpened ?? (_) => fail('A spoken command must not open the detail page.'),
          onVoicePlay: (item, slot) => playback.add((item.id, slot)),
          voiceFactory: (owner, active, event, tool, ended) => mic = _Mic(owner, active, event, tool, ended),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(mic.screenContext, isTrue);
    expect(find.byType(VoiceOverlay), findsOneWidget);
  }

  Future<void> say(WidgetTester t, String text) async {
    mic.event('final', text);
    await t.pumpAndSettle();
  }

  testWidgets('summary and watch progress stay local even if the model proposes a different action', (t) async {
    await open(t);
    await say(t, '这个片子讲什么的？');
    expect(find.text(library.series.summary), findsOneWidget);
    expect(await mic.tool('screen', {}), {'status': 'ok'});
    await say(t, '我上次看到哪里了？');
    expect(find.textContaining('S01E03'), findsOneWidget);
    expect(find.textContaining('已看到 3:07'), findsOneWidget);
    expect(await mic.cloudPlay(library.unrelated.title), {'status': 'ok'});
    expect(mic.local, 2);
    expect(playback, isEmpty);
  });

  testWidgets('current detail context takes precedence and only explicit play uses the focused episode', (t) async {
    await open(t, detail: true);
    await say(t, '这是什么片？');
    expect(find.text('当前详情页的简介'), findsOneWidget);
    await say(t, '我上次看到哪了？');
    expect(find.text('当前详情页的进度'), findsOneWidget);
    await say(t, '播放这个');
    expect(playback, [(library.series.id, 1)]);
  });

  testWidgets('similar works are local, ranked, and replace the previous ordinal context', (t) async {
    await open(t);
    await say(t, '有没有类似的？');
    final overlay = t.widget<VoiceOverlay>(find.byType(VoiceOverlay));
    expect(overlay.heading, '相似影片');
    expect(overlay.items, [library.sameDirector, library.sameGenre]);
    expect(await mic.tool('screen', {}), {'status': 'ok', 'count': 2});
    await say(t, '刚才推荐的第一个讲什么？');
    expect(find.text(library.sameDirector.summary), findsOneWidget);
    await say(t, '播放刚才推荐的第二个');
    expect(playback, [(library.sameGenre.id, null)]);
    expect(await mic.cloudPlay(library.unrelated.title), {'status': 'stale'});
    expect(playback, hasLength(1));
  });

  testWidgets('resume yesterday checks profile time and ignores unrelated screen focus', (t) async {
    await open(t);
    await say(t, '接着昨天的看');
    expect(playback, isEmpty);
    final now = DateTime.now();
    library.series.online!.updatedAt = DateTime(now.year, now.month, now.day - 1, 22).millisecondsSinceEpoch;
    await say(t, '接着昨天的看');
    expect(playback, [(library.series.id, null)]);
  });

  testWidgets('a removed voice candidate is not replaced by a different second card', (t) async {
    await open(t);
    mic.event('partial', '不是这个');
    visible
      ..removeAt(1)
      ..add(library.sameDirector);
    await say(t, '不是这个，是第二个');
    expect(playback, isEmpty);
  });

  testWidgets('a partial only freezes visible ordinals, a later reorder cannot substitute another work', (t) async {
    await open(t);
    mic.event('partial', '播放第二个');
    await t.pump(const Duration(milliseconds: 140));
    expect(mic.local, 0);
    expect(playback, isEmpty);
    expect(await mic.cloudPlay(library.sameGenre.title), {'status': 'denied'});
    visible.insert(0, library.sameDirector);
    mic.event('partial', '播放第二个的第二季');
    await say(t, '播放第二个的第二季第一集');
    expect(playback, [(library.series.id, 2)]);
  });

  testWidgets('interrupt invalidates an ordinal snapshot and late cloud suggestion', (t) async {
    await open(t);
    mic.event('partial', '播放第二个');
    mic.event('interrupt', '');
    visible.insert(0, library.sameDirector);
    expect(await mic.cloudPlay(library.series.title), {'status': 'denied'});
    await say(t, '第二个');
    expect(playback, [(library.sameGenre.id, null)]);
  });

  testWidgets('cross-season collisions and gaps require an exact episode, regardless of provider hints', (t) async {
    await open(t, detail: true);
    for (final text in ['播放第一集', '播放第一季第二集', '播放第二季第三集']) {
      await say(t, text);
      expect(find.textContaining('请手动选集'), findsOneWidget, reason: text);
      expect(await mic.cloudPlay(library.series.title), {'status': 'ambiguous'});
      expect(playback, isEmpty);
    }
    await say(t, '播放第二季第一集');
    expect(playback, [(library.series.id, 2)]);
  });

  testWidgets('a question, private item or invalid ordinal cannot authorize a provider-selected title', (t) async {
    await open(t);
    visible.add(library.private);
    for (final text in ['先别播放第二个', '播放第二个？', '第三个', '第十个']) {
      await say(t, text);
      expect(await mic.cloudPlay(library.series.title), {'status': 'ambiguous'}, reason: text);
      expect(playback, isEmpty);
    }
    await say(t, '厨房日记的导演是谁？');
    expect(await mic.cloudPlay(library.unrelated.title), {'status': 'denied'});
    await say(t, '播放远方来信');
    expect(await mic.cloudPlay(library.unrelated.title), {'status': 'stale'});
    expect(playback, [(library.series.id, null)]);
  });

  testWidgets('provider may not substitute a valid episode from a different season of a named work', (t) async {
    await open(t);
    await say(t, '播放远方来信第二季第一集');
    await mic.tool('play', {'title': library.series.title, 'index': 0, 'season': 1, 'episode': 1});
    await t.pumpAndSettle();
    expect(playback, [(library.series.id, 2)]);
  });

  testWidgets('a proper title cannot be silently shortened to another valid title', (t) async {
    await open(t);
    await say(t, '播放远方来信续集');
    await mic.cloudPlay(library.series.title);
    await t.pumpAndSettle();
    expect(playback, isEmpty);
  });

  testWidgets('an unknown issue opens details on confirmation rather than defaulting to an unrelated episode', (
    t,
  ) async {
    final details = <Work>[];
    await open(t, detailOpened: details.add);
    await say(t, '播放聪明镇最新一期');
    expect(playback, isEmpty);
    expect(details, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(details.map((e) => e.id), [library.town.id]);
    expect(playback, isEmpty);
  });

  testWidgets('an exact named season and episode still play once', (t) async {
    await open(t);
    await say(t, '播放《远方来信》第二季第一集。');
    await mic.tool('play', {'title': library.series.title, 'index': 0, 'season': 2, 'episode': 1});
    await t.pumpAndSettle();
    expect(playback, [(library.series.id, 2)]);
  });

  testWidgets('natural play uses the spoken title once, with no model tool or assumed episode', (t) async {
    await open(t);
    mic.event('partial', '帮我播聪');
    await t.pump(const Duration(milliseconds: 100));
    expect(playback, isEmpty);
    await say(t, '帮我播《聪明镇》。');
    expect(mic.local, 1);
    expect(playback, [(library.town.id, null)]);
    expect(await mic.cloudPlay('聪明镇'), {'status': 'stale'});
    expect(playback, hasLength(1));
  });

  testWidgets('slow subscription search stays pending, no duplicate or false negative from the model', (t) async {
    final slow = _Slow();
    await open(t, slow: slow);
    await say(t, '帮我搜一下现在就出发。');
    await t.pump(const Duration(seconds: 2));
    expect(slow.queries, ['现在就出发']);
    expect(await mic.tool('search', {'title': '出发'}), {'status': 'pending', 'count': 0});
    expect(find.textContaining('正在搜索'), findsOneWidget);
    expect(find.textContaining('没有找到'), findsNothing);
    slow.stream.add(
      SearchBatch([
        VodTitle('现在就出发', [VodEpisode('第一期', 'one')], id: 'go'),
      ]),
    );
    await slow.stream.close();
    await t.pumpAndSettle();
    final overlay = t.widget<VoiceOverlay>(find.byType(VoiceOverlay));
    expect(overlay.items.single.title, '现在就出发');
    expect(overlay.heading, isEmpty);
    expect(find.text('第 1 个'), findsNothing);
    expect(find.textContaining('左右选片'), findsNothing);
    expect(await mic.cloudPlay('出发'), {'status': 'ok', 'count': 1});
    expect(slow.queries, ['现在就出发']);
    expect(playback, isEmpty);
    expect(mic.local, 1);
  });

  testWidgets('ambiguous title and homophone correction require confirmation', (t) async {
    await open(t);
    library.collision = true;
    await say(t, '帮我播远方来信');
    expect((await mic.cloudPlay('远方来信'))['status'], 'ambiguous');
    await say(t, '放聪明阵');
    expect(find.textContaining('你是不是'), findsOneWidget);
    expect(playback, isEmpty);
    await say(t, '第一个');
    expect(playback, [(library.town.id, null)]);
  });

  testWidgets('failed stations are distinct from a valid empty result', (t) async {
    final slow = _Slow();
    await open(t, slow: slow);
    await say(t, '搜现在就出发');
    slow.stream.add(const SearchBatch([], failed: 1));
    await slow.stream.close();
    await t.pumpAndSettle();
    expect(find.textContaining('联网搜索暂不可用'), findsOneWidget);
    expect((await mic.tool('search', {'title': '现在就出发'}))['status'], 'failed');
    expect(playback, isEmpty);
  });

  testWidgets('interrupt cancels pending named play before delayed provider results', (t) async {
    final slow = _Slow();
    await open(t, slow: slow);
    await say(t, '放现在就出发');
    mic.event('interrupt', '');
    slow.stream.add(
      SearchBatch([
        VodTitle('现在就出发', [VodEpisode('第一期', 'one')], id: 'go'),
      ]),
    );
    await slow.stream.close();
    await t.pumpAndSettle();
    expect(playback, isEmpty);
  });

  testWidgets('five AI candidates and two lines of synopsis fit the TV overlay', (t) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final items = List.generate(
      5,
      (index) =>
          TitleHint.parse({
            'title': '家书系列第一部远方来信与寄给未来的明信片第$index集',
            'type': 'series',
            'year': 2011,
            'aliases': <String>[],
            'summary': '这是一封寄往雪山的信，邮递员在收到这封信后踏上漫长的旅途，一路经历变化，结识不同的人。' * 2,
          })!,
    );
    await t.pumpWidget(
      MaterialApp(
        home: VoiceOverlay(
          mic: null,
          heading: '',
          message: '',
          items: const [],
          cursor: 0,
          itemBuilder: (_) => const SizedBox.shrink(),
          choices: TitleChoices(items: items, selected: 4, choose: (_) {}),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text(items.last.title), findsOneWidget);
    expect(find.text(items.last.summary), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('A stale cursor, a long reply and reduced motion fit the voice surface', (t) async {
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final demo =
        VoiceSession('demo', () => true, (_, _) {}, (_, _) async => {}, (_) {})
          ..screenContext = true
          ..level.value = .88
          ..caption.value = '用户说了很长的一句话。' * 12;
    await t.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(960, 540),
            disableAnimations: true,
            textScaler: TextScaler.linear(1.25),
          ),
          child: VoiceOverlay(
            mic: demo,
            heading: '剧名' * 36,
            message: '很长的回答。' * 85,
            cursor: 18,
            items: [library.series, library.series],
            itemBuilder: (n) => SizedBox(width: 168, height: 130, child: Text('候选$n')),
          ),
        ),
      ),
    );
    for (final stage in VoiceStage.values) {
      demo.stage.value = stage;
      await t.pump();
      expect(find.text('候选1'), findsOneWidget);
      expect(t.getBottomLeft(find.text('候选1')).dy, lessThan(t.getTopLeft(find.byType(VoiceStrip)).dy + 3));
      expect(t.takeException(), isNull);
    }
    await t.pumpWidget(const SizedBox.shrink());
    demo.stop();
    await t.pumpAndSettle();
  });

  testWidgets('Live levels leave the underlying view alone and stop scheduling when idle', (t) async {
    var builds = 0;
    final demo =
        VoiceSession('demo', () => true, (_, _) {}, (_, _) async => {}, (_) {})
          ..screenContext = true
          ..stage.value = VoiceStage.listening;
    await t.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            Builder(
              builder: (_) {
                builds++;
                return const SizedBox.expand();
              },
            ),
            Positioned(left: 0, right: 0, bottom: 0, height: 154, child: VoiceStrip(voice: demo)),
          ],
        ),
      ),
    );
    await t.pumpAndSettle();
    final initial = builds;
    for (var frame = 0; frame < 120; frame++) {
      if (frame % 3 == 0) demo.level.value = (frame % 17) / 16;
      if (frame == 42) demo.stage.value = VoiceStage.thinking;
      if (frame == 60) demo.stage.value = VoiceStage.answering;
      if (frame == 90) demo.stage.value = VoiceStage.listening;
      await t.pump(const Duration(microseconds: 16667));
    }
    expect(builds, initial);
    await t.pumpAndSettle();
    expect(t.binding.transientCallbackCount, 0);
    await t.pumpWidget(const SizedBox.shrink());
    demo.stop();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  bool focused(WidgetTester t, Work item) {
    final card = find.byKey(ValueKey('search-hit-${item.id}'));
    return t.widget<TvLift>(find.descendant(of: card, matching: find.byType(TvLift))).focused;
  }

  testWidgets('the first search hit is visibly focused and OK selects it once', (t) async {
    await open(t);
    await say(t, '搜索远方来信');
    expect(focused(t, library.series), isTrue);
    expect(playback, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(playback, [(library.series.id, null)]);
  });

  testWidgets('after the microphone closes, arrows still move the focus and OK plays the highlighted card', (t) async {
    await open(t);
    await say(t, '有没有类似的电影？');
    expect(focused(t, library.sameDirector), isTrue);
    expect(focused(t, library.sameGenre), isFalse);
    mic.stop();
    await t.pumpAndSettle();
    expect(find.byType(VoiceStrip), findsNothing);
    expect(focused(t, library.sameDirector), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(focused(t, library.sameDirector), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(focused(t, library.sameDirector), isFalse);
    expect(focused(t, library.sameGenre), isTrue);
    expect(playback, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(playback, [(library.sameGenre.id, null)]);
  });
}
