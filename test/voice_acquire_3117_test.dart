import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_search.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/media_search.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/search.dart';
import 'package:ghosten_player/pages_tv/living/voice_acquire.dart';
import 'package:ghosten_player/pages_tv/living/voice_session.dart';
import 'package:ghosten_player/pages_tv/living/voice_surface.dart';
import 'package:ghosten_player/pages_tv/living/watch_hub.dart';
import 'package:shared_preferences/shared_preferences.dart';

TitleHint film(String name, {String summary = '', bool series = false, int year = 2010, String key = 'cn.1'}) =>
    TitleHint.parse(<String, dynamic>{
      'title': name,
      'year': year,
      'key': key,
      'type': series ? 'series' : 'movie',
      'aliases': <String>[],
      'summary': summary,
    })!;

class Mic extends VoiceSession {
  Mic(super.owner, super.active, super.event, super.tool, super.ended);
  @override
  Future<void> start() async {
    caption.value = '请说';
  }

  @override
  String get pairedGrant => 'pair';
  void hear(String s) => event('final', s);
}

class Saves extends VoiceSaves {
  Saves(super.hub);
  final saved = <(String, int, int, int)>[];
  bool expired = false;
  @override
  Future<VoiceDestination?> destination(String? grant) async =>
      expired ? null : (member: '家庭', account: 'acct', grant: grant!);
  @override
  Future<String> submit(
    VoiceDestination binding,
    String title,
    int year,
    int season,
    int episode,
    bool Function() active,
  ) async {
    if (!active() || binding.grant != 'pair') throw StateError('wrong target');
    saved.add((title, year, season, episode));
    return '已提交找片';
  }
}

void main() {
  const dream = '帮我找那部在梦里一层层做梦，靠旋转的陀螺分辨现实的电影，然后保存到夸克网盘';
  final inception = film('盗梦空间', summary: '盗梦者潜入他人梦境，把想法植入潜意识。层层嵌套的梦中梦、旋转的陀螺和折叠的城市。');
  test('extracts exactly one public subject and only matching evidence', () {
    for (final request in ['把《盗梦空间》存到我的夸克网盘里', '帮我去搜索盗梦空间的资源，然后转存到夸克', '找一下盗梦空间并保存到夸克网盘', '把电影盗梦空间的资源放到夸克网盘上']) {
      final cmd = VoiceAcquisition.parse(request)!;
      expect(cmd.query, '盗梦空间', reason: request);
      expect(cmd.unambiguous(inception), isTrue);
      expect(cmd.lookup.toString(), isNot(contains('夸克')));
    }
    expect(VoiceAcquisition.parse('帮我找你的名字并存到夸克')!.query, '你的名字');
    final cmd = VoiceAcquisition.parse(dream)!;
    expect(cmd.lookup['mode'], 'clues');
    expect(cmd.unambiguous(inception), isTrue);
    expect(cmd.unambiguous(film('假片', summary: '梦里的人和别的故事')), isFalse);
    expect(cmd.unambiguous(film('无证据', key: '', summary: inception.summary)), isFalse);
    final space = VoiceAcquisition.parse('帮我找一个人被困在火星上靠种土豆活下来的电影并保存到夸克')!;
    expect(space.unambiguous(film('火星救援', summary: '宇航员独自被困火星，靠种植土豆维持生存，等待救援。', year: 2015)), isTrue);
    expect(VoiceAcquisition.parse('找2010年版盗梦空间存到夸克')!.accepts(film('盗梦空间', year: 2021)), isFalse);
  });
  test('negative, simulated, conditional, batch, question and read-only never grant a transfer', () {
    for (final s in [
      '找盗梦空间',
      '只找资源不要保存到夸克',
      '请不要把盗梦空间存到夸克',
      '只查夸克片源',
      '取消转存',
      '别保存到夸克',
      '这个能存到夸克吗？',
      '你说帮我存到夸克',
      '如果找到了就保存到夸克',
      '怎么把电影放到夸克',
      '把https://example.org保存到夸克',
      '请把账号密码存到夸克',
      '把全集存到夸克',
      '把《甲》和《乙》存到夸克',
      '把甄嬛传第0集存到夸克',
      '第九个存到夸克',
    ]) {
      expect(VoiceAcquisition.parse(s), isNull, reason: s);
    }
  });
  late LivingLibrary lib;
  late Mic mic;
  late Saves saves;
  late List<Data> queries;
  Future<void> open(WidgetTester t, List<TitleHint> answers, {Completer<List<TitleHint>>? slow}) async {
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    t.view.physicalSize = const Size(960, 540);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    lib = LivingLibrary(await SharedPreferences.getInstance());
    queries = [];
    saves = Saves(WatchHub.of(lib));
    await t.pumpWidget(
      MaterialApp(
        home: SearchPage(
          library: lib,
          overlay: const VoiceTarget(),
          voiceSaves: saves,
          onOpen: (_) => fail('must not open details'),
          onVoicePlay: (_, _) => fail('must not play'),
          voiceFactory: (a, b, c, d, e) => mic = Mic(a, b, c, d, e),
          engine: MediaSearch(
            paired: (_) async => true,
            movies: (data, owner, valid, stage) async {
              queries.add(data);
              if (slow != null) {
                stage('codex');
                return slow.future;
              }
              return answers;
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    lib.dispose();
  }

  testWidgets('final transcript alone drives a single save, a provider cannot invent it', (t) async {
    await open(t, [inception]);
    mic.event('partial', dream);
    await t.pump(const Duration(milliseconds: 150));
    expect(queries, isEmpty);
    mic.hear(dream);
    await mic.tool('find_movie', {'query': '其他', 'title': '恶意替换'});
    await t.pump();
    await t.pumpAndSettle();
    expect(queries.single['query'], isNot(contains('夸克')));
    expect(saves.saved, [('盗梦空间', 2010, 0, 0)]);
    expect(t.takeException(), isNull);
    await close(t);
  });
  testWidgets('remakes wait for a real ordinal and do not start playback', (t) async {
    await open(t, [film('沙丘', year: 1984), film('沙丘', year: 2021, key: 'cn.2')]);
    mic.hear('找沙丘存到夸克');
    await t.pumpAndSettle();
    expect(find.text('保存到夸克'), findsOneWidget);
    await mic.tool('play', {'index': 2});
    expect(saves.saved, isEmpty);
    mic.hear('第二个');
    await t.pumpAndSettle();
    expect(saves.saved, [('沙丘', 2021, 0, 0)]);
    await close(t);
  });
  testWidgets('low confidence requires an explicit choice, including by remote', (t) async {
    await open(t, [film('海上追踪')]);
    mic.hear(dream);
    await t.pumpAndSettle();
    expect(saves.saved, isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(saves.saved, [('海上追踪', 2010, 0, 0)]);
    await close(t);
  });
  testWidgets('missing series slot asks, then accepts only the exact spoken slot', (t) async {
    await open(t, [film('远方来信', series: true)]);
    mic.hear('把远方来信保存到夸克');
    await t.pumpAndSettle();
    expect(saves.saved, isEmpty);
    expect(find.textContaining('第几季'), findsOneWidget);
    mic.hear('第二季第三集');
    await t.pumpAndSettle();
    expect(saves.saved, [('远方来信', 2010, 2, 3)]);
    await close(t);
  });
  testWidgets('exit during slow resolution cannot authorize a late write', (t) async {
    final slow = Completer<List<TitleHint>>();
    await open(t, [], slow: slow);
    mic.hear(dream);
    await t.pump();
    expect(find.textContaining('AI 正在核实'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    slow.complete([inception]);
    await t.pumpAndSettle();
    expect(saves.saved, isEmpty);
    await close(t);
  });
  testWidgets('natural microphone timeout still allows the requested lookup, never reopens recording', (t) async {
    final slow = Completer<List<TitleHint>>();
    await open(t, [], slow: slow);
    mic.hear(dream);
    await t.pump();
    mic.stop();
    await t.pump(const Duration(seconds: 24));
    slow.complete([inception]);
    await t.pumpAndSettle();
    expect(saves.saved, [('盗梦空间', 2010, 0, 0)]);
    expect(find.byType(VoiceStrip), findsNothing);
    await close(t);
  });
  testWidgets('leaving the foreground revokes an unresolved request even after returning', (t) async {
    final slow = Completer<List<TitleHint>>();
    await open(t, [], slow: slow);
    mic.hear(dream);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    slow.complete([inception]);
    await t.pumpAndSettle();
    expect(saves.saved, isEmpty);
    await close(t);
  });
  testWidgets('late guesses can be selected with a fresh explicit long press', (t) async {
    await open(t, [film('甲片'), film('乙片', key: 'cn.2')]);
    mic.hear(dream);
    await t.pumpAndSettle();
    final original = mic;
    mic.stop();
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.contextMenu);
    await t.pump(const Duration(milliseconds: 610));
    await t.sendKeyUpEvent(LogicalKeyboardKey.contextMenu);
    expect(mic, isNot(same(original)));
    mic.hear('第二个');
    await t.pumpAndSettle();
    expect(saves.saved, [('乙片', 2010, 0, 0)]);
    await close(t);
  });
  testWidgets('no login or permission cancels before seeking a resource', (t) async {
    await open(t, [inception]);
    saves.expired = true;
    mic.hear(dream);
    await t.pump();
    expect(queries, isEmpty);
    expect(saves.saved, isEmpty);
    await close(t);
  });
}
