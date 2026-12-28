import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/art.dart';
import 'package:ghosten_player/pages_tv/living/library.dart';
import 'package:ghosten_player/pages_tv/living/vod_library.dart';
import 'package:ghosten_player/pages_tv/living/voice_command.dart';
import 'package:ghosten_player/pages_tv/living/voice_intent.dart';
import 'package:ghosten_player/pages_tv/living/watch_intent.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final cases = {
    'pause': '暂停 先暂停一下 帮我停一下 请暂停播放 停下',
    'resume': '继续 继续播放 接着看吧 恢复播放 续播',
    'recent': '接着昨天的看 接着昨晚没看完的 继续播放我昨天看的 昨晚看的接着看 上次看的继续播放',
    'next': '下一集 帮我播放下一集 切到下一集 看下一集 跳到下一集',
    'play': '不是这个，是第二个 不是这集，是第二十二集 播放这个 播放第一季第二十六集 放第１５集',
    'switchSource': '这集有点卡，换个流畅的 换个稳定的版本 有点卡 这集太卡了，帮我换个顺畅点的 换一个同版本的源',
    'higherQuality': '换个清楚点的 换个清晰点的 切换到高清 提升画质 换个更高清的源',
    'replay': '刚才他说什么 刚才她说了什么？ 我刚刚没听清楚 刚才没听清 刚才那句话讲的啥',
    'seek': '倒回15秒 快进十秒 快进3分钟20秒 回退３０秒 快退一分半',
    'subtitles': '打开中文字幕 开启简体中文字幕 切换到中文字幕 把中文字幕打开 显示中文字幕',
    'hideSubtitles': '关掉字幕 把字幕关掉 关闭中文字幕 隐藏字幕 关一下字幕',
    'mandarin': '换成国语 换成普通话 切换到国语音轨 用普通话 改成国语配音',
    'sleep': '半小时后暂停 再看三十分钟就停 十分钟后停止播放 一个小时后暂停 定时十五分钟后停止',
    'skipIntro': '跳过片头 跳过这一集的片头曲 帮我跳一下片头 跳过开头 略过片头',
    'named': '放聪明镇 播放聪明镇第一集 播放《甄嬛传》 帮我播放远方来信第二季第一集 播放现在就出发',
    'search': '搜现在就出发 查一下甄嬛传 搜索聪明镇 千问，帮我搜一下，现在就出发！ 找一下《金粉世家》',
    'latest': '播放现在就出发最新一期 我想看现在就出发最新一期 放最新一期的《现在就出发》 播放《现在就出发》的最新一期 播放最新一期的现在就出发',
    'rescue': '帮我找个夸克的版本，找到了告诉我 找一个更稳定的片源 搜一下夸克资源 寻找一个更快的版本 找个流畅的片源',
    'deny': '不要播放第二个 不是第二个 别放聪明镇 不要换成国语 不用关掉字幕 播放第一个还是第二个 换线路然后打开字幕 刚才他说什么电影 别找个稳定的版本 暂停还是继续',
  };
  for (final e in cases.entries) {
    final expected = e.key;
    for (final text in e.value.split(' ')) {
      test('33 voice $expected $text', () {
        final control = parseVoiceCommand(text);
        final named = spokenRequest(text);
        final task = watchRequest(text);
        final action =
            task?.action.name ??
            ((control?.replay ?? false)
                ? 'replay'
                : control?.action == VoiceAction.clarify
                ? 'deny'
                : control?.action.name ??
                    (named == null
                        ? 'deny'
                        : named.latestIssue
                        ? 'latest'
                        : named.play
                        ? 'named'
                        : 'search'));
        expect(action, e.key);
        if (action == 'replay') expect(control?.seconds, -10);
        if (action == 'latest') expect(named?.title, '现在就出发');
        if (action == 'recent') expect(control?.yesterday, !text.contains('上次'));
        if (text.startsWith('不是这个')) expect(control?.index, 2);
        if (text.startsWith('不是这集')) expect(control?.episode, 22);
      });
    }
  }
  test('100 distinct phrases', () {
    expect(cases.values.expand((list) => list.split(' ')).toSet(), hasLength(100));
  });
  test('latest dated main episode excludes extras and rejects split, undated and future labels', () {
    final now = DateTime(2026, 12);
    int? latest(List<String> names) => latestMainIssue(
      Work.result(VodTitle('现在就出发', [for (final name in names) VodEpisode(name, 'asset')], id: 'variety')),
      clock: now,
    );
    expect(latest(['20260701 正片', '2026-08-01', '20260901 加更']), 1);
    expect(latest(['20260701', '20260701']), isNull);
    expect(latest(['20260701', '20260801（上）']), isNull);
    expect(latest(['20260701', '20260230']), isNull);
    expect(latest(['20260701', '第十一期']), isNull);
    expect(latest(['20260701', '20270930']), isNull);
  });
  test('search tray is bounded, unique, volatile and cleared with history', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final lib = LivingLibrary(prefs);
    addTearDown(lib.dispose);
    ['A', 'B', 'C', 'D', 'E', 'F', 'B', 'https://not-a-title', ''].forEach(lib.submittedText);
    expect(lib.recentQueries, ['B', 'F', 'E', 'D', 'C']);
    expect(prefs.getKeys().any((k) => prefs.get(k).toString().contains('F')), isFalse);
    await lib.clearHistory();
    expect(lib.recentQueries, isEmpty);
    await lib.toggleLive();
    expect(lib.showLive, isFalse);
    await lib.toggleLargeText();
    expect(lib.largeText, isTrue);
  });
  test('rapid cursor changes only build entering and leaving tiles', () {
    final cache = ShelfFaces();
    var built = 0;
    void render(int cursor) {
      for (var i = 0; i < 5; i++) {
        cache.tile(i, i == cursor, false, () {
          built++;
          return const TileProgress(.5);
        });
      }
    }

    render(0);
    render(1);
    render(0);
    expect(built, 9);
  });
}
