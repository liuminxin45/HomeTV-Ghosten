import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/voice_command.dart';
import 'package:ghosten_player/pages_tv/living/voice_intent.dart';

void main() {
  void check(
    List<String> utterances,
    VoiceAction expected, {
    int seconds = 0,
    int season = 0,
    int episode = 0,
    int index = 0,
  }) {
    for (final input in utterances) {
      final command = parseVoiceCommand(input);
      expect(command?.action, expected, reason: input);
      expect(
        (command!.seconds, command.season, command.episode, command.index),
        (seconds, season, episode, index),
        reason: input,
      );
    }
  }

  test('summary, progress and similar works retain the visible reference', () {
    check([
      '这个片子讲什么的？',
      '这是什么片？',
      '这部讲的什么',
      '这个电视剧讲的是什么',
      '嗯，那个，这部剧，讲的啥呀？',
      '我想问一下，这部讲的是什么？',
      '这部电影说的是什么？',
      '介绍一下这部剧',
      '它讲了什么故事？',
      '本剧的剧情简介',
    ], VoiceAction.synopsis);
    check(['介绍一下刚刚推荐的第二部', '第二个讲的是什么？'], VoiceAction.synopsis, index: 2);
    check(['我上次看到哪里了？', '呃，我上次看到哪了？', '我上次看到第几集了？', '这部剧我看到哪了', '我的观看进度'], VoiceAction.progress);
    check(['第3部我上次看到哪一集了？'], VoiceAction.progress, index: 3);
    check([
      '有没有类似的电视剧？',
      '有没有类似的？',
      '有什么类似的电影推荐吗？',
      '再推荐几部像这样的电影',
      '推荐几部和这个类似的',
      '有没有和这部电影差不多的片子？',
    ], VoiceAction.similar);
    check(['还有和第一个类似的电影吗？'], VoiceAction.similar, index: 1);
  });

  test('one-based selection, episode and season are independent', () {
    check(['播放这个', '播放', '开始播放', '就这部吧', '打开这部电视剧'], VoiceAction.play);
    check(['第二个', '给我播放第二个', '第二个不错，播放一下。', '放一下你刚才推荐的第二部', '就选刚推荐的第二个'], VoiceAction.play, index: 2);
    check(['帮我播放第十五集。', '第 １５ 集', '播放本剧的第15集', '跳到第十五集'], VoiceAction.play, episode: 15);
    check(['播放第一季第二十六集', '播放第１季第26话'], VoiceAction.play, season: 1, episode: 26);
    check(['播放刚刚推荐的第三个的第二季第一百零三集'], VoiceAction.play, index: 3, season: 2, episode: 103);
    check(['第二千零一十四集'], VoiceAction.play, episode: 2014);
  });

  test('seek sign and units, one intentional replay offset', () {
    check(['快进两分钟', '帮我快进120秒'], VoiceAction.seek, seconds: 120);
    check(['快进三分二十秒', '快进3分钟20秒'], VoiceAction.seek, seconds: 200);
    check(['刚才没听清', '我刚才没听清楚', '刚才他说什么？'], VoiceAction.seek, seconds: -10);
    check(['倒回15秒', '往回退十五秒钟'], VoiceAction.seek, seconds: -15);
    check(['快退半分钟', '后退三十秒', '回退３０秒'], VoiceAction.seek, seconds: -30);
    check(['快退一分半'], VoiceAction.seek, seconds: -90);
    check(['快进一小时二十五分钟十秒'], VoiceAction.seek, seconds: 5110);
  });

  test('local playback commands', () {
    check(['先暂停一下', '请帮我暂停播放', '暂停'], VoiceAction.pause);
    check(['继续', '继续播放', '接着看吧', '续播', '恢复播放'], VoiceAction.resume);
    check(['下一集', '播放下一集', '切到下一集'], VoiceAction.next);
    check(['换个源', '换一条线路', '切换到另一条线路', '换个同版本的源', '这个源太卡了', '这个源太卡了，换一个', '换条播放线路'], VoiceAction.switchSource);
    check(['换个清晰点的', '切换到高清', '换个更高清的源', '提高画质', '换个清晰点儿的', '换个清晰度更高的线路'], VoiceAction.higherQuality);
    check(['跳过片头', '跳过片头曲'], VoiceAction.skipIntro);
    check(['打开中文字幕', '开启简体中文字幕', '切换到中文字幕', '把中文字幕打开'], VoiceAction.subtitles);
  });

  test('sleep duration needs a timer or stop, never operate the TV power', () {
    check(
      ['半小时后停止播放', '半个小时后暂停', '30分钟后自动关闭播放', '定时30分钟', '设置一个30分钟的睡眠定时器', '设置睡眠定时器为三十分钟'],
      VoiceAction.sleep,
      seconds: 1800,
    );
    check(['一个半小时后停止播放', '90分钟后停', '再看一个半小时就停'], VoiceAction.sleep, seconds: 5400);
    check(['24小时后停止播放'], VoiceAction.sleep, seconds: 86400);
    check(['取消定时', '取消定时暂停播放', '取消睡眠定时器', '关闭睡眠定时'], VoiceAction.cancelSleep);
  });

  test('ambiguous or unsafe controls cannot fall back to a different choice', () {
    check([
      '不要播放第二个',
      '请别暂停',
      '别快进十秒',
      '不要打开中文字幕',
      '取消播放第二个',
      '能不能暂停？',
      '继续播放吗？',
      '播放第二个？',
      '第二个还是第三个',
      '先暂停再继续',
      '播放第一集然后下一集',
      '播放第一季',
      '播放第零集',
      '播放第0季第一集',
      '第0个',
      '第100季第1集',
      '第一百百集',
      '第十十集',
      '第二百三集',
      '第10000集',
      '第二，三集',
      '我想知道播放第二个',
      '我想问一下暂停',
      '能不能换个更清晰的？',
      '别换个源',
      '快退0秒',
      '快进-5秒',
      '快进1，2秒',
      '快进五分钟六十秒',
      '定时0分钟',
      '25小时后停止播放',
      '定时关机',
      '快进',
      '换线路然后打开字幕',
      '这个',
    ], VoiceAction.clarify);
  });

  test('public search, named works, non-context questions and research pass through', () {
    for (final input in [
      '',
      '你好',
      '辛特尔。',
      '《下一集》',
      '帮我搜索下一集',
      '找一下甄嬛传',
      '播放远方来信第二季第一集',
      '播放《三体》第 1 集',
      '甄嬛传讲的是什么？',
      '三体第二季什么时候更新？',
      '下一集什么时候更新？',
      '这部剧有中文字幕吗？',
      '第一集的导演是谁？',
      '这部剧的导演是谁？',
      '帮我查一下远方来信什么时候首播',
      '推荐两部动画片',
      '有没有类似甄嬛传的剧？',
      '今年有哪些好看的电影？',
      '三十分钟',
      '退出',
      '取消任务',
    ]) {
      expect(parseVoiceCommand(input), isNull, reason: input);
    }
  });

  test('the search fallback keeps final-question punctuation and refuses non-playback commands', () {
    for (final input in [
      '播放远方来信？',
      '播放远方来信?！',
      '播放远方来信吗',
      '不要播放远方来信',
      '我想问一下播放第二个',
      '播放第二个还是第三个',
      '第二个？',
      '播放远方来信然后暂停',
      '搜索播放列表',
      '刚刚播放的是什么',
      '请问什么时候播放远方来信',
      '取消播放第二个',
      '帮我快进一分钟',
      '播放第一季',
    ]) {
      expect(spokenPlayback(spokenText(input)), isFalse, reason: input);
    }
    expect(spokenTitle('辛特尔？'), isNull);
    for (final input in ['帮我播放远方来信第二季第一集。', '播放《甄嬛传》', '第二个', '播放第一集', '播放第二个', '继续看']) {
      expect(spokenPlayback(spokenText(input)), isTrue, reason: input);
    }
  });
}
