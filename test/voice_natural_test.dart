import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/voice_command.dart';
import 'package:ghosten_player/pages_tv/living/voice_intent.dart';

void main() {
  void check(String text, String title, {required bool play, int season = 0, int episode = 0}) {
    expect(parseVoiceCommand(text), isNull, reason: text);
    final request = spokenRequest(text);
    expect(request, isNotNull, reason: text);
    expect(request!.title, title, reason: text);
    expect(request.play, play, reason: text);
    expect(request.season, season, reason: text);
    expect(request.episode, episode, reason: text);
    expect(explicitSearch(text), !play, reason: text);
    expect(spokenPlayback(text), play, reason: text);
    expect(spokenTitle(text), title, reason: text);
  }

  test('casual search keeps the whole name including 现在 and 就', () {
    for (final text in [
      '搜现在就出发',
      '搜，现在就出发。',
      '帮我搜一下《现在就出发》吧！',
      '请给我搜索综艺现在就出发。',
      '麻烦你帮我找找有没有“现在就出发”这档综艺',
      '有没有现在就出发？',
      '看看有没有《现在就出发》？',
      '帮我找一个叫《现在就出发》的综艺节目',
      '能不能帮我搜一下现在就出发？',
      '你帮我查查，现在就出发，谢谢。',
      '千问，帮我搜一下，现 在 就 出 发！',
    ]) {
      check(text, '现在就出发', play: false);
    }
    check('我想搜《Bloody Smart》', 'Bloody Smart', play: false);
    check('搜索《不要回答》', '不要回答', play: false);
    check('搜《下一集》', '下一集', play: false);
    check('搜看不见的客人', '看不见的客人', play: false);
  });

  test('spoken imperatives can target a unique named work without a cloud tool', () {
    for (final text in [
      '播聪明镇',
      '放聪明镇',
      '放一下聪明镇。',
      '帮我播《聪明镇》',
      '播一下，聪明镇。',
      '给我放一下，电视剧《聪明镇》。',
      '继续看聪明镇',
      '接着放聪明镇',
      '请你帮我继续播放《聪明镇》。',
      '我想看聪明镇',
      '我想看一下聪明镇',
      '我想看看聪明镇',
      '麻烦帮我把聪明镇放一下吧！',
      '帮我打开聪明镇这部剧',
      '我要看“聪明镇”',
    ]) {
      check(text, '聪明镇', play: true);
    }
    check('播放远方来信续集', '远方来信续集', play: true);
    check('放《你好，李焕英》', '你好,李焕英', play: true);
    check('给我放不为人知的故事', '不为人知的故事', play: true);
    check('我想看流浪地球2', '流浪地球2', play: true);
    check('放《第一集》', '第一集', play: true);
    check('播放叫我第一名', '叫我第一名', play: true);
  });

  test('numbered slots are validated by the same parser as screen controls', () {
    check('放聪明镇的第一集', '聪明镇', play: true, episode: 1);
    check('播放聪明镇第二季，第三集。', '聪明镇', play: true, season: 2, episode: 3);
    check('播《聪明镇》，第 ２ 季第 三十六 话。', '聪明镇', play: true, season: 2, episode: 36);
    check('我想看甄嬛传第七十六集', '甄嬛传', play: true, episode: 76);
    check('我想看，甄嬛传的第１０集', '甄嬛传', play: true, episode: 10);
    check('搜一下聪明镇第一集', '聪明镇', play: false, episode: 1);
    check('放《现在就出发》第二季', '现在就出发第二季', play: false, season: 2);
    check('找现在就出发第2季', '现在就出发第2季', play: false, season: 2);
    check('我想看现在就出发最新一期', '现在就出发', play: false);
    check('放最新一期的《现在就出发》', '现在就出发', play: false);
    check('播放《现在就出发》第三期', '现在就出发', play: false);
    check('我想看现在就出发第二季第6期', '现在就出发第二季', play: false, season: 2);
  });

  test('a screen command must stay with the screen', () {
    for (final text in ['播放第二个', '续播', '继续看', '这个', '下一集', '播放下一集', '播放第一集', '播放第二个的第二季第一集', '刚才推荐的第二个', '打开中文字幕']) {
      expect(parseVoiceCommand(text), isNotNull, reason: text);
      expect(spokenRequest(text), isNull, reason: text);
    }
  });

  test('recommendation prompts stay open for the assistant', () {
    for (final text in [
      '给我找几部好看的电影',
      '我想看一部喜剧',
      '帮我搜一些悬疑片',
      '我想看科幻电影',
      '放个喜剧片',
      '找点好看的',
      '找找有没有悬疑片',
      '搜三部国产动作电影',
      '我想看高分国产电视剧',
    ]) {
      expect(spokenRequest(text), isNull, reason: text);
      expect(spokenTitle(text), isNull, reason: text);
      expect(spokenPlayback(text), isFalse, reason: text);
    }
    check('我想看《喜剧》', '喜剧', play: true);
    check('播喜剧之王', '喜剧之王', play: true);
  });

  test('invalid slots, queries, negative and compound requests cannot authorize playback', () {
    for (final text in [
      '聪明镇',
      '我昨天说过帮我播聪明镇',
      '我想问一下播放聪明镇',
      '播聪明镇？',
      '放《聪明镇》吗？',
      '播放聪明镇吗',
      '帮我播聪明镇好不好',
      '帮我放聪明镇可以吗',
      '帮我放聪明镇还是甄嬛传',
      '播聪明镇然后暂停',
      '不要播放聪明镇',
      '先别放聪明镇',
      '取消播放聪明镇',
      '放不了聪明镇',
      '找找有没有更快的夸克资源',
      '查一下聪明镇什么时候更新',
      '介绍一下聪明镇',
      '放《聪明镇》《甄嬛传》',
      '放聪明镇第0集',
      '放聪明镇第十十集',
      '放聪明镇第0季第一集',
      '放聪明镇第100季第一集',
      '放聪明镇第10000集',
      '放聪明镇第二，三集',
      '播放聪明镇第二集第三集',
      '放一下来自：分享/家庭录像',
      '播放https://example.com',
      '播放文件.mkv',
      "播放${'长' * 256}",
    ]) {
      expect(spokenRequest(text), isNull, reason: text);
      expect(spokenPlayback(text), isFalse, reason: text);
    }
  });
}
