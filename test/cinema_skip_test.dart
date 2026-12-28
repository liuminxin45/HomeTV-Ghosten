import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _up = LogicalKeyboardKey.arrowUp;
const _down = LogicalKeyboardKey.arrowDown;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;
const _ok = LogicalKeyboardKey.select;
const _menu = LogicalKeyboardKey.contextMenu;
const _back = LogicalKeyboardKey.escape;

Future<void> _keys(WidgetTester tester, List<LogicalKeyboardKey> keys) async {
  for (final key in keys) {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }
}

Future<void> _mount(
  WidgetTester tester,
  VodTitle title,
  Future<void> Function(int, int) save, {
  Future<void> Function(int, int?)? play,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(960, 540);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final library = LivingLibrary(await SharedPreferences.getInstance());
  addTearDown(library.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: CinemaDetail(
        library: library,
        item: Work.result(title),
        onPlay: play ?? (_, _) async {},
        onFavorite: () async {},
        onSkip: save,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('whole series draft supports 5-second adjustments, exact current position, cancel and reset', (
    tester,
  ) async {
    final title = VodTitle(
      '测试长剧',
      [for (var i = 1; i <= 36; i++) VodEpisode('第 $i 集', 'video-$i', duration: 2700000, position: i == 1 ? 73300 : 0)],
      id: 'series',
      category: '剧集',
      introSeconds: 20,
      endingSeconds: 30,
    );
    final saved = <(int, int)>[];
    await _mount(tester, title, (intro, ending) async => saved.add((intro, ending)));
    expect(find.text('片头片尾'), findsNothing);
    await _keys(tester, [_right, _right, _right, _right, _ok]);
    expect(find.text('片头片尾'), findsOneWidget);
    await _keys(tester, [_ok]);
    expect(find.text('用当前进度 1:13 设置片头'), findsOneWidget);
    await _keys(tester, [_right, _down, _left, _back]);
    expect(saved, isEmpty);
    expect(title.introSeconds, 20);
    expect(title.endingSeconds, 30);
    await _keys(tester, [_ok, _ok, _down, _down, _ok, _down, _right, _ok]);
    expect(saved, [(73, 35)]);
    expect(title.startFor(0).inMilliseconds, 73300);
    expect(title.startFor(1).inSeconds, 73);
    expect(find.textContaining('跳片头 1:13'), findsOneWidget);
    expect(find.textContaining('连播跳片尾 0:35'), findsOneWidget);
    await _keys(tester, [_ok, _ok, _down, _down, _down, _ok, _ok]);
    expect(saved, [(73, 35), (0, 0)]);
    expect(find.textContaining('跳片头 1:13'), findsNothing);
  });
  testWidgets('skip dialog retains draft on failure and respects bounds', (tester) async {
    final title = VodTitle(
      '双集',
      [VodEpisode('第1集', 'video-1', position: 601000, duration: 2700000), VodEpisode('第2集', 'video-2')],
      id: 'series',
      introSeconds: 295,
      endingSeconds: 15,
    );
    var calls = 0;
    await _mount(tester, title, (intro, ending) async {
      if (++calls == 1) throw StateError('vault');
    });
    await _keys(tester, [_menu]);
    expect(find.textContaining('用当前进度'), findsNothing);
    await _keys(tester, [_right, _right, _down, _left, _left, _left, _left, _up, _ok]);
    expect(find.text('5:00'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
    expect(find.textContaining('未保存'), findsOneWidget);
    expect(title.introSeconds, 295);
    await _keys(tester, [_ok]);
    expect(calls, 2);
    expect(title.introSeconds, 300);
    expect(title.endingSeconds, 0);
  });
  testWidgets('movie has no timing editor and version names contain only vetted quality and audio', (tester) async {
    final title = VodTitle(
      '测试电影',
      [
        VodEpisode(
          '正片',
          'private:q.a.id',
          primary: 'A的账号 4K 国语',
          sourceName: '姓名',
          alternatives: [const VodRoute('隐藏站名 1080p 粤语', 'https://video.invalid/path?key=sensitive')],
        ),
      ],
      id: 'movie',
      category: '电影',
    );
    final picks = <(int, int?)>[];
    await _mount(tester, title, (_, _) async => fail('unavailable'), play: (ep, route) async => picks.add((ep, route)));
    expect(find.text('片头片尾'), findsNothing);
    await _keys(tester, [_menu]);
    expect(find.text('自动选择'), findsOneWidget);
    expect(find.textContaining('国语'), findsOneWidget);
    expect(find.textContaining('粤语'), findsOneWidget);
    for (final field in ['账号', '姓名', '站名', 'sensitive', 'https://', 'private:']) {
      expect(find.textContaining(field), findsNothing);
    }
    await _keys(tester, [_down, _down, _ok, _menu, _ok]);
    expect(picks, [(0, 1), (0, null)]);
  });
}
