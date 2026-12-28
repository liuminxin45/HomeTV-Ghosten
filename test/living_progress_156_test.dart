import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/cinema.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/naming_index.dart';
import 'package:ghosten_player/pages_tv/living/naming_progress.dart';
import 'package:ghosten_player/pages_tv/living/quark_index.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

NameItem item(String status, {bool missing = false, bool retry = false, bool bundle = false}) {
  final file = IndexedVideo(
    key: 'q.a.$status',
    name: '旧城第1集.mp4',
    folders: const ['旧城'],
    available: !missing,
    bundle: bundle,
  );
  return NameItem(file, {'status': status, 'title': '旧城', if (retry) 'retryAt': 1});
}

class Sample extends LivingLibrary {
  Sample(super.prefs);
  @override
  List<Work> get shelfWorks => [
    for (int i = 0; i < 10; i++) Work.result(VodTitle('测试电影$i', [VodEpisode('正片', 'movie-$i')], id: 'test-$i')),
  ];
  @override
  Map<String, int> get metadataStats => {'posters': 10, 'privateWorks': 12};
  int changes = 0;
}

void main() {
  test('counts only main files and keeps review distinct from confirmed names and pending work', () {
    final stats = ProgressCounter();
    for (final status in [
      'local',
      'manual',
      'provided',
      'applied',
      'unknown',
      'review',
      'pending',
      'queued',
      'failed',
      'extra',
    ]) {
      stats.add(item(status));
    }
    stats.add(item('queued', missing: true));
    stats.add(item('pending', bundle: true));
    stats.add(item('failed', retry: true));
    stats.add(null);
    final p = stats.snapshot(AiConnection.ready);
    expect(p.total, 12);
    expect(p.identified, 4);
    expect(p.applied, 1);
    expect(p.review, 3);
    expect(p.failed, 1);
    expect(p.processed, 8);
    expect(p.waiting, 4);
    expect(p.queued, 1);
  });
  testWidgets('wall progress changes without refreshing the grid or moving focus, stays private', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final lib = Sample(await SharedPreferences.getInstance());
    final node = FocusNode();
    addTearDown(node.dispose);
    lib.addListener(() => lib.changes++);
    void report(String profile, AiConnection state, String task) {
      lib.reportNames(
        NamingIndex(profile, {'1': item('local'), '2': item('unknown'), '3': item(task), '4': item('failed')}, {}),
        state,
      );
    }

    report('家庭', AiConnection.offline, 'pending');
    String opened = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: CinemaWall(
            library: lib,
            focusNode: node,
            active: true,
            onHeader: () {},
            onManage: () {},
            onOpen: (w) => opened = w.title,
            onSearch: () {},
          ),
        ),
      ),
    );
    node.requestFocus();
    await tester.pumpAndSettle();
    expect(find.textContaining('等待连接电脑'), findsOneWidget);
    expect(find.textContaining('封面 10/12'), findsNothing);
    expect(find.text('3 / 4'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('library-progress'))).value, .75);
    expect(lib.namingProgress.value!.identified, 1);
    expect(lib.namingProgress.value!.review, 1);
    expect(lib.namingProgress.value!.failed, 1);
    expect(lib.metadataStats, {'posters': 10, 'privateWorks': 12});
    report('家庭', AiConnection.disabled, 'pending');
    await tester.pump();
    expect(find.byKey(const ValueKey('library-progress')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    report('家庭', AiConnection.ready, 'queued');
    await tester.pump();
    expect(find.text('正在整理'), findsOneWidget);
    expect(lib.namingProgress.value!.queued, 1);
    report('其他', AiConnection.ready, 'applied');
    await tester.pump();
    expect(find.text('3 / 4'), findsOneWidget);
    report('家庭', AiConnection.ready, 'applied');
    await tester.pump();
    expect(find.byKey(const ValueKey('library-progress')), findsNothing);
    expect(find.text('正在整理'), findsNothing);
    expect(lib.namingProgress.value!.processed, 4);
    expect(lib.namingProgress.value!.identified, 2);
    expect(lib.namingProgress.value!.applied, 1);
    expect(lib.changes, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(opened, '测试电影1');
    report('家庭', AiConnection.ready, 'queued');
    await tester.pump();
    expect(find.byKey(const ValueKey('library-progress')), findsOneWidget);
    await lib.switchMember('儿童');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('library-progress')), findsNothing);
    expect(find.textContaining('封面 10/12'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
