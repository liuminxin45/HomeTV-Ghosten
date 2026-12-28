import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/clip_player.dart';
import 'package:ghosten_player/pages_tv/living/live.dart';
import 'package:ghosten_player/pages_tv/living/live_data.dart';
import 'package:ghosten_player/pages_tv/living/motion.dart';
import 'package:ghosten_player/pages_tv/living/tv_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _source = LiveSource(id: 'list', name: '家庭频道', url: 'https://example.org/tv/index.m3u?token=secret');
const _playlist = '''
#EXTM3U x-tvg-url="epg.xml.gz"
#EXTINF:-1 tvg-id="news" group-title="新闻,资讯",第一台
live.m3u8?token=1
#EXTINF:-1 tvg-name="TV 2",第二台
#EXTGRP:体育
https://example.org/2.m3u8
#EXTINF:-1,重复频道
https://example.org/2.m3u8
#EXTINF:-1,忽略本地文件
file:///tmp/secret
''';
const _xml = '''
<tv>
<channel id="two"><display-name>TV2</display-name></channel>
<programme channel="news" start="20260101120000 +0800" stop="20260101130000 +0800"><title>甲 &amp; 乙</title></programme>
<programme channel="news" start="20260101110000 +0800" stop="20260101120000 +0800"><title>上一场</title></programme>
<programme channel="two" start="20260101040000 +0000" stop="20260101050000 +0000"><title><![CDATA[直播]]></title></programme>
</tv>
''';

void main() {
  final list = parseM3u(_source, Uri.parse(_source.url), _playlist);

  test('M3U channels resolve relative streams, match stable ids and omit duplicates', () {
    expect(list.channels.map((c) => c.name), ['第一台', '第二台']);
    expect(list.channels.map((c) => c.group), ['新闻,资讯', '体育']);
    expect(list.suggestedGuide, 'https://example.org/tv/epg.xml.gz');
    expect(list.guide, isEmpty);
    expect(list.channels.first.url, 'https://example.org/tv/live.m3u8?token=1');
    final refreshed = parseM3u(_source, Uri.parse(_source.url), _playlist.replaceFirst('token=1', 'token=2'));
    expect(refreshed.channels.first.id, list.channels.first.id);
    expect(() => parseM3u(_source, Uri.parse(_source.url), '<html>error</html>'), throwsA(isA<LiveError>()));
    expect(() => liveUrl('https://name:password@host/stream'), throwsA(isA<LiveError>()));
    expect(() => liveUrl('file:///tmp/secret'), throwsA(isA<LiveError>()));
  });

  test('HLS is one playable channel, never separate video segments', () {
    for (final text in [
      '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1024\nlow.m3u8',
      '#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXTINF:5,\n123.ts\n#EXTINF:5,\n124.ts',
    ]) {
      final source = parseM3u(_source, Uri.parse(_source.url), text);
      expect(source.channels.single.url, _source.url);
    }
  });

  test('streamed XMLTV matches tvg-id and display-name, handles offsets and expiry', () async {
    final now = DateTime.utc(2026, 1, 1, 4);
    final guide = await parseXmltv(
      Stream.fromIterable([_xml.substring(0, 25), _xml.substring(25)]),
      list.channels,
      now,
    );
    final first = guide[list.channels.first.id]!.single;
    expect(first.title, '甲 & 乙');
    expect(first.start.toUtc(), now);
    expect(first.playing(now), isTrue);
    expect(first.playing(first.end), isFalse);
    expect(guide[list.channels.last.id]!.single.title, '直播');
  });

  test('XMLTV without stop uses the next programme for this channel', () async {
    const data =
        '<tv>'
        ' <programme channel="news" start="202601010600"><title>第二场</title></programme>'
        ' <programme channel="news" start="202601010500"><title>第一场</title></programme>'
        ' </tv>';
    final now = DateTime.utc(2026, 1, 1, 5, 30);
    final schedule = await parseXmltv(Stream.value(data), list.channels, now);
    final current = schedule[list.channels.first.id]!.single;
    expect(current.title, '第一场');
    expect(current.end.toUtc(), DateTime.utc(2026, 1, 1, 6));
  });

  test('reads local M3U and compressed XMLTV and rejects an unavailable source', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final base = 'http://127.0.0.1:${server.port}';
    final today = DateTime.now().toUtc();
    String stamp(DateTime time) => time.toIso8601String().substring(0, 10).replaceAll('-', '');
    final xml = _xml
        .replaceAll('20260101040000 +0000', '${stamp(today)}000000 +0000')
        .replaceAll('20260101050000 +0000', '${stamp(today.add(const Duration(days: 1)))}000000 +0000');
    server.listen((req) async {
      switch (req.uri.path) {
        case '/tv':
          req.response.add(utf8.encode(_playlist));
        case '/guide.xml.gz':
          req.response.add(gzip.encode(utf8.encode(xml)));
        default:
          req.response.statusCode = HttpStatus.notFound;
      }
      await req.response.close();
    });
    final source = await compute(
      loadLiveSource,
      LiveSource(id: 'local', name: '列表', url: '$base/tv', guide: '$base/guide.xml.gz'),
    );
    expect(source.channels, hasLength(2));
    expect((await compute(loadLiveGuide, source))[source.channels.last.id]!.single.title, '直播');
    await expectLater(
      compute(loadLiveSource, LiveSource(id: 'bad', name: '列表', url: '$base/bad')),
      throwsA(isA<LiveError>()),
    );
  });

  const vault = MethodChannel('living/vault');
  const player = MethodChannel('com.ghosten.player/player');
  final values = <String, String>{};
  final calls = <MethodCall>[];
  Future<void> open(WidgetTester tester, {bool empty = false}) async {
    SharedPreferences.setMockInitialValues({});
    values.clear();
    calls.clear();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(vault, (call) async {
      if (call.method == 'read') return values[call.arguments];
      if (call.method == 'delete') {
        values.remove(call.arguments);
      } else if (call.method == 'write') {
        final args = call.arguments as Map<Object?, Object?>;
        values[args['key']! as String] = args['value']! as String;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(player, (call) async {
      calls.add(call);
      return call.method == 'canPip' ? false : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(vault, null);
      messenger.setMockMethodCallHandler(player, null);
    });
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    if (!empty) await LiveVault.saveSources([list]);
    await tester.pumpWidget(MaterialApp(theme: ThemeData.dark(), home: const LivePage()));
    await tester.pumpAndSettle();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }

  testWidgets('Channel list hides technical controls until requested and keeps one active row', (tester) async {
    await open(tester);
    final focus = find.byWidgetPredicate((w) => w is TvLift && w.focused);
    expect(focus, findsOneWidget);
    expect(find.text('更多'), findsNothing);
    expect(find.byIcon(TvIcons.more_horiz_rounded), findsNothing);
    expect(find.text('暂未添加节目单'), findsNothing);
    expect(find.text('来源'), findsNothing);
    expect(find.textContaining('XMLTV'), findsNothing);
    expect(find.textContaining('token='), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('来源'), findsOneWidget);
    expect(find.text('更多'), findsNothing);
    expect(focus, findsOneWidget);
    expect(find.descendant(of: focus, matching: find.text('收藏')), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.text('来源'), findsNothing);
    expect(focus, findsOneWidget);
    expect(calls, isEmpty);
  });

  testWidgets('embedded channels support hold, restore sidebar and scroll a full list', (tester) async {
    await open(tester);
    await tester.pumpWidget(const SizedBox());
    final source = _source.withChannels([
      for (var i = 1; i <= 10; i++) LiveChannel('list:$i', '频道 $i', 'https://example.org/$i.m3u8', '节目', '', ''),
    ]);
    await LiveVault.saveSources([source]);
    final panel = FocusNode();
    addTearDown(panel.dispose);
    var returned = 0;
    Widget page({required bool active}) => MaterialApp(
      home: PopScope(canPop: false, child: LivePage(panelFocus: panel, onHeader: () => returned++, active: active)),
    );
    await tester.pumpWidget(page(active: false));
    await tester.pumpAndSettle();
    expect(panel.hasFocus, isFalse);
    expect(find.text('频道 1'), findsWidgets);
    expect(tester.getTopLeft(find.text('频道列表')).dy, inInclusiveRange(40, 54));
    await tester.pumpWidget(page(active: true));
    panel.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    await tester.pump(const Duration(milliseconds: 650));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await key(tester, LogicalKeyboardKey.select);
    expect((await LiveVault.read()).saved, {'list:1'});
    await key(tester, LogicalKeyboardKey.escape);
    expect(returned, 0);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    final label = find.text('频道 2');
    final before = tester.getTopLeft(label).dy;
    await key(tester, LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 46));
    expect(tester.getTopLeft(label).dy, inExclusiveRange(before - 57, before));
    for (var i = 0; i < 6; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    await tester.pumpAndSettle();
    expect(find.text('频道 10'), findsWidgets);
    expect(find.text('频道 5'), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(returned, 1);
    await key(tester, LogicalKeyboardKey.escape);
    expect(returned, 2);
  });

  testWidgets('empty guide receives focus and allows adding and removing an HLS channel', (tester) async {
    await open(tester, empty: true);
    await key(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('M3U 频道列表'), findsOneWidget);
    expect(find.text('手机填写地址'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('HLS 直播地址'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(tester.widget<EditableText>(find.byType(EditableText).first).focusNode.hasFocus, isTrue);
    tester.testTextInput.enterText('https://example.org/single.m3u8');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    expect(tester.widget<EditableText>(find.byType(EditableText).at(1)).focusNode.hasFocus, isTrue);
    tester.testTextInput.enterText('单频道');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await key(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect((await LiveVault.read()).sources.single.channels.single.name, '单频道');
    expect(find.text('单频道'), findsWidgets);
    await key(tester, LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除来源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认移除'));
    await tester.pumpAndSettle();
    expect(values, isEmpty);
    expect(find.text('添加频道'), findsOneWidget);
  });

  testWidgets('sample HLS is an explicit VOD choice, never a preloaded live station', (tester) async {
    await open(tester, empty: true);
    expect(values, isEmpty);
    expect(find.textContaining('大雄兔'), findsNothing);
    await key(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect((await LiveVault.read()).sources.single.url, liveDemoUrl);
    expect(calls, isEmpty);
    await key(tester, LogicalKeyboardKey.select);
    final demo = tester.widget<ClipPlayer>(find.byType(ClipPlayer));
    expect(demo.asset, liveDemoUrl);
    expect(demo.isLive, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });

  testWidgets('D-pad favorite, group filter, channel switching, disposal order and restore', (tester) async {
    await open(tester);
    expect(find.text('全部频道'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.select);
    expect((await LiveVault.read()).saved, {list.channels.first.id});
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('我的收藏'), findsOneWidget);
    expect(find.text('第二台'), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.select);
    expect(tester.widget<ClipPlayer>(find.byType(ClipPlayer)).asset, list.channels.first.url);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(tester.widget<ClipPlayer>(find.byType(ClipPlayer)).asset, list.channels.last.url);
    expect(
      calls.map((c) => c.method),
      containsAllInOrder(['init', 'setSource', 'play', 'dispose', 'init', 'setSource', 'play']),
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect((await LiveVault.read()).last, list.channels.last.id);
    expect(find.text('上次'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(const MaterialApp(home: LivePage()));
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.select);
    expect(tester.widget<ClipPlayer>(find.byType(ClipPlayer)).asset, list.channels.last.url);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  });
}
