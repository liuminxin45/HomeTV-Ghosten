import 'media_text.dart';

/// Commands accepted on the TV from a final transcript only. Nothing in this
/// vocabulary grants permission to open a work, change versions or send data.
enum VoiceAction {
  synopsis,
  progress,
  similar,
  play,
  seek,
  pause,
  resume,
  next,
  switchSource,
  higherQuality,
  skipIntro,
  subtitles,
  hideSubtitles,
  mandarin,
  recent,
  sleep,
  cancelSleep,
  clarify,
}

class VoiceCommand {
  const VoiceCommand(
    this.action, {
    this.seconds = 0,
    this.season = 0,
    this.episode = 0,
    this.index = 0,
    this.replay = false,
    this.yesterday = false,
  });

  final VoiceAction action;

  /// Signed offset for seek, positive duration for sleep.
  final int seconds;

  /// Zero means unspecified. Consumers must resolve unique, exact episode slots.
  final int season, episode;

  /// One-based visible choice. Zero refers to the current work.
  final int index;
  final bool replay, yesterday;
}

const _clarify = VoiceCommand(VoiceAction.clarify);
const _number = r'[零〇一二两三四五六七八九十百千0-9]{1,8}';
const _digit = '[一二两三四五六七八九]';
final _hundreds = RegExp('^(?:$_digit百(?:零$_digit|$_digit十$_digit?)?|$_digit?十$_digit?)\$');

/// Media metadata is deliberately forgiving of odd file names. Spoken numeric
/// slots must reject malformed units, e.g. 第十十集 or 第二百三集.
int _value(String? token) {
  if (token == null) return 0;
  final text = token.replaceAll('〇', '零');
  if (!text.contains(RegExp('[十百千]'))) return mediaOrdinal(text) ?? -1;
  if (_hundreds.hasMatch(text)) return mediaOrdinal(text)!;
  if (!text.startsWith(RegExp('$_digit千'))) return -1;
  final thousands = mediaOrdinal(text[0])! * 1000;
  final rest = text.substring(2);
  if (rest.isEmpty) return thousands;
  if (rest.contains('百') && _hundreds.hasMatch(rest)) return thousands + mediaOrdinal(rest)!;
  if (!RegExp('^零$_digit(?:十$_digit?)?\$').hasMatch(rest)) return -1;
  return thousands + mediaOrdinal(rest.substring(1))!;
}

const _current = '(?:当前|正在看|正在播放|选中|刚才推荐|你刚推荐|刚才说|刚才|刚刚)的?';
const _item = '(?:[这那](?:一?[部个](?:电影|电视剧|剧|片子?|视频)?|集)|本(?:剧|片)|它)';
const _reference = '(?:(?:$_current)?$_item|$_current(?:电影|电视剧|剧|片子?|视频)?)';
const _choice = '(?:(?:你)?(?:刚刚|刚才|刚)?你?(?:推荐|说|提到|介绍)的?)?第(?<choice>$_number)(?:个|部|条)';
final _target = RegExp('(?:$_choice|$_reference)');

/// Match the entire sentence with at most one subject removed. A proper title
/// remains in the sentence so a request about it falls through to normal Q&A.
VoiceCommand? _about(String text) {
  final target = _target.firstMatch(text);
  final s = target == null ? text : text.replaceRange(target.start, target.end, '');
  final index = _value(target?.namedGroup('choice'));
  if (target?.namedGroup('choice') != null && (index < 1 || index > 9999)) return _clarify;
  if (RegExp(
    r'^(?:请问|问|告诉我|说一下|查一下)?(?:我|咱们|我们)?(?:上次|之前|刚才|刚刚|已经|现在|目前)?我?'
    r'(?:看到|看到了|看完|看到过|看过|播放到|播放到了|看到的是)(?:哪[里儿]?|第?几集|哪一?集|哪一?季第?几集|什么地方|什么位置|第?几分钟)(?:了|啦)?[啊呀呢]?$'
    r'|^(?:我|我的)?(?:上次的?)?的?(?:观看|播放|续看)进度(?:是多少|到哪了|呢)?$',
  ).hasMatch(s)) {
    return VoiceCommand(VoiceAction.progress, index: index);
  }
  if (RegExp(
        r'^(?:请问|问|说说|讲讲|介绍一下|介绍下|说一下|告诉我)?(?:主要|大概|到底)?'
        r'(?:[这那]?是(?:什么|啥)(?:电影|片子?|电视剧|剧)|[说讲演]的?是?(?:什么|啥)(?:样的)?(?:故事|内容|剧情)?|[说讲演]了(?:什么|啥)(?:故事|内容|剧情)?|'
        r'的?(?:剧情|内容|故事|影片)?(?:简介|梗概|介绍|大纲)|的?(?:剧情|内容)是(?:什么|啥))的?[啊呀呢]?$',
      ).hasMatch(s) ||
      (target != null && RegExp(r'^(?:介绍一下|介绍下|说说|讲讲|介绍)$').hasMatch(s))) {
    return VoiceCommand(VoiceAction.synopsis, index: index);
  }
  if (RegExp(
    r'^(?:还?有没有|还有|有|有啥|有什么|(?:再)?推荐(?:一下|下|一[些部个]|几[部个]|点|些)?|找(?:一下|一[些部个]|几部|点|些)?|我?想看)?'
    r'(?:跟|和|与)?(?:类似|相似|差不多|一样|同类|同类型|同风格|像这样)的?'
    r'(?:其他|别的)?(?:电影|剧集|剧|电视剧|片子?|作品|视频|节目)?(?:推荐)?(?:吗|么|嘛|呢|没有)?$',
  ).hasMatch(s)) {
    return VoiceCommand(VoiceAction.similar, index: index);
  }
  return null;
}

const _verb = '(?:开始播放|继续播放|播放|打开|放一下|放|我想看|我要看|看|选择|选|跳到|切到|换到|播)';
const _suffix = '(?:(?:不错|挺好|挺好的)?(?:开始播放|播放|放一下|播放一下|放|开始看|开始播|播一下|打开|看一下))';
final _play = RegExp(
  '^(?<just>就)?(?<verb>$_verb)?(?:一下)?(?:从)?'
  '(?:(?<subject>$_choice|$_reference)的?)?'
  '(?:(?:第(?<season>$_number)季的?)?第(?<episode>$_number)(?:集|话))?'
  '(?:开始)?(?<suffix>$_suffix)?\$',
);

VoiceCommand? _selection(String text) {
  if (const {'播放', '开始播放', '放一下', '播放一下'}.contains(text)) return const VoiceCommand(VoiceAction.play);
  final match = _play.firstMatch(text);
  if (match == null) return null;
  final index = _value(match.namedGroup('choice'));
  final season = _value(match.namedGroup('season'));
  final episode = _value(match.namedGroup('episode'));
  if ((match.namedGroup('choice') != null && (index < 1 || index > 9999)) ||
      (match.namedGroup('season') != null && (season < 1 || season > 99)) ||
      (match.namedGroup('episode') != null && (episode < 1 || episode > 9999))) {
    return _clarify;
  }
  if (episode == 0 && index == 0) {
    if (match.namedGroup('subject') == null) return null;
    if (match.namedGroup('just') == null && match.namedGroup('verb') == null && match.namedGroup('suffix') == null) {
      return _clarify;
    }
  }
  return VoiceCommand(VoiceAction.play, index: index, season: season, episode: episode);
}

const _duration = '(?:($_number)个?半?小时|半个?小时)?(?:($_number)分(?:钟|半)?|半分钟?)?(?:($_number)秒钟?)?';
final _period = RegExp('^$_duration\$');

int _seconds(String text) {
  final m = _period.firstMatch(text);
  if (m == null || text.isEmpty) return 0;
  final hours = _value(m[1]), minutes = _value(m[2]), seconds = _value(m[3]);
  if (hours < 0 || minutes < 0 || seconds < 0) return 0;
  final halfHour = text.contains('半小时') || text.contains('半个小时');
  final halfMinute = text.contains('分半') || text.contains('半分');
  if ((halfHour && (minutes != 0 || seconds != 0 || halfMinute)) ||
      (halfMinute && seconds != 0) ||
      (m[1] != null && minutes >= 60) ||
      (m[2] != null && seconds >= 60)) {
    return 0;
  }
  return hours * 3600 + (halfHour ? 1800 : 0) + minutes * 60 + (halfMinute ? 30 : 0) + seconds;
}

final _seek = RegExp(r'^(?:再)?(快进|快退|后退|倒退|倒回|回退|退回|退(?=[0-9零〇一二两三四五六七八九十百千半])|往回(?:退|倒)?|向后退|往后退|向前跳|往前跳|跳过)(.+)$');
final _timer = RegExp(
  r'^(?:(?:设置?|开启|打开)(?:一?个)?(?:为)?|再(?:看|播放|播)|(?:播放|看))?(?:(?:睡眠)?定时(?:器)?(?:设置)?为?)?'
  r'([0-9一二两三四五六七八九十百千零〇半个小时分钟秒]+)(?:以?后|之后)?'
  r'(?:就|自动)?(?:停(?:止|下)?(?:播放|播)?|暂停(?:播放)?|关掉|关闭(?:播放|播放器)?|(?:的?睡眠)?定时(?:停止播放|器)?|睡眠)?$',
);

VoiceCommand? _transport(String text) {
  if (RegExp(r'^(?:我)?(?:刚才|刚刚|刚|刚才那句|上一句|这一句|这句|上句)?(?:我)?没(?:有)?听清(?:楚)?(?:了)?$').hasMatch(text)) {
    return const VoiceCommand(VoiceAction.seek, seconds: -10, replay: true);
  }
  final seek = _seek.firstMatch(text);
  if (seek != null) {
    final seconds = _seconds(seek[2]!);
    if (seconds < 1 || seconds > 86400) return _clarify;
    final forward = const {'快进', '跳过', '向前跳', '往前跳'}.contains(seek[1]);
    return VoiceCommand(VoiceAction.seek, seconds: forward ? seconds : -seconds);
  }
  if (RegExp(r'^(?:取消|停止|关掉|关闭|清除)(?:睡眠)?定时(?:器|停止播放|关闭|暂停(?:播放)?)?$').hasMatch(text)) {
    return const VoiceCommand(VoiceAction.cancelSleep);
  }
  final timer = _timer.firstMatch(text);
  if (timer != null && text.contains(RegExp('定时|停|关|睡眠'))) {
    final seconds = _seconds(timer[1]!);
    return seconds < 1 || seconds > 86400 ? _clarify : VoiceCommand(VoiceAction.sleep, seconds: seconds);
  }
  return null;
}

final _controls = <VoiceAction, RegExp>{
  VoiceAction.pause: RegExp(r'^(?:暂停(?:一下|下)?(?:播放)?|停一下|停下|停止播放)$'),
  VoiceAction.resume: RegExp(r'^(?:继续|接着|恢复|续播|接着上次|从上次(?:看到的地方|看的地方|的地方)?(?:继续|接着))(?:放|播|看|播放|看下去)?$'),
  VoiceAction.next: RegExp(r'^(?:跳到|切到|换到|播放|放|播|看|接着看|继续看|跳转到)?下一?集$'),
  VoiceAction.skipIntro: RegExp(r'^(?:跳过|跳掉|略过|跳一下|跳)(?:这[一]?集的?)?(?:片头曲?|开头)$'),
  VoiceAction.subtitles: RegExp(r'^(?:(?:打开|开启|开|显示|切换到|换成|切到|用)(?:一下)?(?:简体)?中文字幕|把?(?:简体)?中文字幕(?:打开|开启|显示出来))$'),
  VoiceAction.hideSubtitles: RegExp(r'^(?:(?:关掉|关闭|隐藏|关了|关)(?:一下)?(?:中文)?字幕|把?(?:中文)?字幕(?:关掉|关闭|隐藏|关了))$'),
  VoiceAction.mandarin: RegExp(r'^(?:切换|换|切|改|用)(?:成|为|到)?(?:国语|普通话)(?:版|音轨|配音)?$'),
  VoiceAction.switchSource: RegExp(
    r'^(?:(?:这集|这个|这一集|这部片子|画面|现在)?(?:有点|太|好|一直|老是)?卡(?:顿)?了?)?(?:请)?(?:帮我|给我)?(?:切换|换|切)(?:到|成)?(?:一?[个条])?(?:更)?(?:流畅|稳定|顺畅|不卡)(?:一点|点)?的?(?:线路|版本|片源)?$|'
    r'^(?!卡$)(?:这[个条]?|当前的?)?(?:播放)?(?:线路|源|片源|资源|视频)?(?:有点|太|真|一直|老是)?卡(?:顿)?了?(?:换一?个(?:源|线路)?)?$'
    r'|^(?:切换|换|切)(?:成|到)?(?:一下|一?[个条]|另[一]?[个条]|下[一]?[个条])?(?:同一?版本的?)?(?:播放)?(?:线路|源|片源|资源)$',
  ),
  VoiceAction.higherQuality: RegExp(
    r'^(?:换|切|切换|调)(?:成|到|一?个|一?条)?(?:画质)?(?:更|最)?(?:高清|清晰|清楚|清晰度更高|高画质)(?:一?点儿?|一些)?的?(?:版本|线路|片源|源|画质)?$'
    r'|^(?:提高|提升)(?:一下)?(?:画质|清晰度)$',
  ),
};

// Keep ordinary questions ("下一集什么时候更新？") out of the control path.
// Do not turn a question about a control into the corresponding imperative.
final _question = RegExp(
  r'谁|哪位|演员|主演|导演|首播|上映|上线|播出|开播|更新|什么时候|多久|怎么|为什么|多少钱|'
  r'有没有(?:中文字幕|高清|字幕)|(?:有|带)(?:中文)?字幕吗|(?:第几|多少)集',
);
final _mutation = RegExp(
  r'播放|快进|快退|回退|后退|倒退|倒回|暂停|跳过|下一集|继续|接着|字幕|切换|换源|换线|定时|'
  r'换(?:个|条|一个|一条)|停止|没听清|第[0-9一二两三四五六七八九十百千零〇]+[个部条季集话]|(?:放|选|看|播|就)[这那]个',
);
final _unsafe = RegExp(
  r'[?？]|(?:吗|么|呢|嘛|可不可以|行不行|好不好)$|'
  r'^(?:不|别|先别|禁止|能不能|能否|是否|可否|可以|会不会|取消播放|问|我想问|我想知道)|'
  r'还是|或者|然后|再来|但是|同时|不要|别再|别放|别播|别选|别看|不想|不用',
);
final _partial = RegExp(
  r'^(?:播放|打开|选择?|放|看|播|换到|切到|跳到|就)?(?:第[一二两三四五六七八九十百千万零〇0-9]+[个部条季集话]|这个|那个|这部|那部)'
  r'|^(?:暂停|快进|快退|跳过|定时|睡眠定时|设置定时|换源|换线路)',
);

/// Null leaves public title searches and general conversation to the existing flow.
/// A rejected control consumes the turn locally; never let a cloud proposal
/// reinterpret a negation or choose between two incompatible commands.
VoiceCommand? parseVoiceCommand(String input) {
  if (input.length > 256) return _clarify;
  final text = normalizeMediaText(input)
      .replaceAll(RegExp(r'\s+'), '')
      .replaceFirst(RegExp(r'[。.!,]+$'), '')
      .replaceFirst(RegExp(r'^(?:(?:嗯|呃|哎|诶|你好|那个,|就是,),?)+'), '')
      .replaceFirst(RegExp(r'^(?:麻烦|请)?(?:帮我|给我|替我|你)?(?:先)?'), '')
      .replaceFirst(RegExp(r'[啊呀吧]+$'), '');
  if (text.isEmpty) return null;
  // A transcript like "1,2" must never become the twelfth episode.
  final s = text.replaceAll(',', '');
  if (RegExp(r'[0-9零〇一二两三四五六七八九十百千],[0-9零〇一二两三四五六七八九十百千]').hasMatch(text) && _mutation.hasMatch(s)) {
    return _clarify;
  }
  // Only a complete correction with a fresh ordinal can supersede a negation.
  final correction = RegExp(r'^不是(?:这个|这部|这集)(?:是|要|选|换成|播放)(第[一二两三四五六七八九十百零〇0-9]+(?:个|部|集))$').firstMatch(s);
  if (correction != null) return _selection(correction[1]!) ?? _clarify;
  if (RegExp(r'^(?:刚才|刚刚|刚|上一句)(?:那句|那句话)?(?:他|她|他们|她们)?(?:说|讲)(?:了|的)?(?:什么|啥)(?:了|来着)?[?？]?$').hasMatch(s)) {
    return const VoiceCommand(VoiceAction.seek, seconds: -10, replay: true);
  }
  if (RegExp(
    r'^(?:(?:继续播放|接着|继续|播放|续播|接着看|继续看|接着播|继续播)(?:我)?(?:昨天|昨晚|上次|刚才)(?:看过|没看完|看的|看|看到一半)?的?(?:那一?部|那个|那一?集|电影|电视剧)?(?:看|播放|播|放)?|(?:昨天|昨晚|上次)(?:我)?(?:没看完|看)的(?:那一?部|那个)?(?:接着|继续)(?:看|播|播放))$',
  ).hasMatch(s)) {
    return VoiceCommand(VoiceAction.recent, yesterday: s.contains('昨'));
  }
  final about = _about(s.replaceFirst(RegExp(r'^(?:问一下|我想问一下|我想知道|我想问)'), '').replaceFirst(RegExp(r'\?+$'), ''));
  if (about != null) return about;
  if (RegExp(r'^(?:搜|找|查一下)|《').hasMatch(s) || _question.hasMatch(s)) return null;
  if (_unsafe.hasMatch(s)) return _mutation.hasMatch(s) ? _clarify : null;

  for (final entry in _controls.entries) {
    if (entry.value.hasMatch(s)) return VoiceCommand(entry.key);
  }
  final transport = _transport(s);
  if (transport != null) return transport;
  final selection = _selection(s);
  if (selection != null) return selection;
  return _partial.hasMatch(s) ? _clarify : null;
}
