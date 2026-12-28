import 'agent_search.dart';
import 'episode_inventory.dart';
import 'library.dart';
import 'media_text.dart';
import 'voice_command.dart';

// Keep question marks through both the final transcript and the later tool
// callback. "播放第二个？" must never become "播放第二个".
String spokenText(String value) => value.trim().replaceAll(RegExp(r'[，。！,.!\s]+$'), '').trim();
String _normalize(String value) => normalizeMediaText(value).replaceAll(RegExp(r'[《》“”\s]'), '').toLowerCase();

/// An explicit request for one named work. Zero means no such number was
/// spoken. A season without an episode is a search, never a guessed SxE1.
final class SpokenRequest {
  const SpokenRequest(this.title, {required this.play, this.season = 0, this.episode = 0, this.latestIssue = false});
  final String title;
  final bool play, latestIssue;
  final int season, episode;
}

// A short imperative must start the sentence. In particular, "播" inside a
// question, a report of what happened, or a negation grants no permission.
final _lead = RegExp(
  r'^(?:(?:嗯|呃|哎|诶|你好|千问|小千|小问),?)*'
  r'(?:(?:麻烦|请|劳驾)你?,?)?你?(?:先|再)?(?:帮我|帮忙|给我|替我)?,?(?:先|再)?',
);
final _lookup = RegExp(
  r'^(?:(?:能不能|可不可以|可以|能|我想|我要)(?:帮我|给我)?|请问)?'
  r'(?:(?:搜索|搜一搜|搜搜|搜|找一找|找找|找|查一查|查查|查)(?:一?下)?,?(?:(?:看看?,?)?有没有)?|(?:看看|看一下)?有没有)',
);
final _start = RegExp(
  r'^(?:(?:我想|我要|我想要|我还想|我还要)?(?:(?:继续|接着|开始)?(?:播放|播|放)|续播|打开|接着看|继续看)|'
  r'(?:我想要|我还想|我想|我要|想要|想|就)看看?)(?:一?下)?',
);
final _bringUp = RegExp(r'^把(.+?)(?:打开|播放|播|放)(?:出来|一?下)?$');
const _type = '(?:电视剧|电影|剧集|综艺节目|综艺|动画片|动漫|歌曲)';
final _description = RegExp('^(?:(?:一部|一个|一档|那个|那部|那档)?$_type(?:叫做?|名叫)?|(?:一部|一个|一档|那个|那部|那档)(?:叫做?|名叫)),?');
final _trailingType = RegExp('(?:这部剧|(?:这部|这档|这个)$_type|这(?:档|个)节目|(?<=[》”"」])的$_type)\$');
// Leave open-ended requests for the recommender. Quoted names take precedence.
final _ideas = RegExp(
  r'^(?:(?:几|[一二两三四五六七八九十0-9]+)[部个档种]|一?[些点]|个|部|好看的|适合|有没有|最近的?|最新的?)|'
  r'^(?:国产|国内|国外|欧美|美国|日本|韩国|好莱坞|经典|高分|热门|好看|搞笑|喜剧|爱情|科幻|悬疑|古装|动作|惊悚|恐怖|犯罪|'
  r'武侠|动画|动漫|纪录|历史|推理|冒险|奇幻|战争|剧情|青春|都市|家庭|治愈|励志|真人秀|脱口秀)*'
  r'(?:类|类型)?的?(?:片子?|电影|电视剧|剧集?|综艺(?:节目)?|节目|视频|动漫)?$',
);
final _nonTitle = RegExp(
  r'取消|先等|不要|不想|不用|不准|别播|别放|别看|没让|无法|不了|不能|还是|或者|然后|接下来|同时|'
  r'有没有|能否|是否|可否|为什么|怎么|什么|哪个|几集|多少|谁演|是谁|剧情|导演|主演|演员|'
  r'首播|更新|上映|推荐|类似|片源|资源|转存|缓存|下载|网盘|播放记录|观看记录|历史记录|观看历史|'
  r'^(?:这个|那个|这部|那部|本片|本剧|当前|刚才|刚刚|上次|第几|的|一下|一部|一个|不了|不出|出来|列表|器|放|播|映|出时间|天气|气温)|'
  r'(?:吗|呢|么|嘛|行不行|好不好|对不对|可以不|在哪|好了没|没有|怎么办|可以|好看|能看)$|[,、;。?]',
);
const _digits = '[0-9零〇一二两三四五六七八九十百千]+';
final _latest = RegExp(r'^最新一?[期集话]的?|,?的?最新一?[期集话]$');
final _issue = RegExp(',?的?,?第$_digits期\$');
final _slots = RegExp(',?的?,?(?=第)(?:(第$_digits季),?的?,?)?(第$_digits[集话])?\$');
final _unfinished = RegExp('第(?:$_digits|几)[季集话期个部条]|第$_digits\$');
final _quotes = RegExp(r'^《([^《》]+)》$|^“([^“”]+)”$|^"([^"]+)"$|^「([^「」]+)」$');

/// The text is authoritative. Only a final transcript may trigger the request.
/// Screen references and transport commands belong to parseVoiceCommand.
SpokenRequest? spokenRequest(String input) {
  if (input.length > 256) return null;
  final clean = spokenText(normalizeMediaText(input));
  if (clean.isEmpty) return null;
  var s =
      clean.replaceAll(RegExp(r'(?<=[\u3400-\u9fff])\s+|\s+(?=[\u3400-\u9fff])'), '').replaceFirst(_lead, '').trim();
  final search = _lookup.firstMatch(s);
  final prefix = search ?? _start.firstMatch(s);
  if (prefix == null && !s.startsWith('把')) return null;
  if (parseVoiceCommand(clean) != null) return null;
  var play = search == null;
  if (play && s.contains('?')) return null;
  if (!play) s = s.replaceFirst(RegExp(r'\?+$'), '').replaceFirst(RegExp(r'(?:吗|么|嘛|呢)$'), '');
  s = s.replaceFirst(RegExp(r',?(?:谢谢你?|麻烦了)$'), '').replaceFirst(RegExp(r'[啊呀吧啦]+$'), '');
  if (prefix != null) {
    s = s.substring(prefix.end);
  } else {
    final bringUp = _bringUp.firstMatch(s);
    if (bringUp == null) return null;
    s = bringUp[1]!;
  }
  s = s.replaceFirst(RegExp(r'^[,:、\s]+'), '').replaceFirst(_description, '').replaceFirst(_trailingType, '').trim();
  // Variety shows may be split, date-labelled or incomplete. A spoken issue
  // number or "latest" is not an episode index. Show the work for selection.
  final browse = _latest.firstMatch(s) ?? _issue.firstMatch(s);
  final latestIssue = play && browse != null && browse[0]!.contains('最新') && browse[0]!.contains('期');
  if (browse != null) {
    s = s.replaceRange(browse.start, browse.end, '').trim();
    play = false;
  }
  int season = 0, episode = 0;
  final slot = _slots.firstMatch(s);
  if (slot != null) {
    if (browse != null && slot[2] != null) return null;
    // Share the strict ordinal grammar and bounds used for on-screen choices.
    final selection = parseVoiceCommand('播放${slot[1] ?? ''}${slot[2] ?? '第一集'}');
    if (selection?.action != VoiceAction.play || selection!.episode == 0) return null;
    season = selection.season;
    if (slot[2] != null) {
      episode = selection.episode;
    } else {
      play = false;
    }
    s = s.substring(0, slot.start).trim();
  }
  final quoted = _quotes.firstMatch(s);
  if (quoted != null) {
    s = (quoted[1] ?? quoted[2] ?? quoted[3] ?? quoted[4]!).trim();
  } else if (_ideas.hasMatch(s) ||
      _nonTitle.hasMatch(s) ||
      _unfinished.hasMatch(s) ||
      RegExp('[《》“”"「」]').hasMatch(s)) {
    return null;
  }
  if (s.isEmpty) return null;
  if (slot != null && slot[2] == null) s += slot[1]!;
  if (!canLookUpTitle(s) || s.length > 40) return null;
  return SpokenRequest(s, play: play, season: season, episode: episode, latestIssue: latestIssue);
}

/// Hypotheses are only looked up on this device. Never interpret a partial as an action.
String? spokenTitle(String input) {
  final request = spokenRequest(input);
  if (request != null) return request.title;
  final clean = spokenText(input);
  final tail = clean.replaceFirst(_lead, '');
  if (_lookup.hasMatch(tail) || _start.hasMatch(tail)) return null;
  if (clean.isEmpty ||
      RegExp(
        r'有什么|有没|不要|不想|别放|换成|更新|查一下|第.+[季集个部]|播放|继续|上次|接着|想看|推荐|类似|最近|哪个|什么|谁|怎么|为何|为什么|多少|高清|导演|主演|演员|取消|了吗|吗$|[？?]',
      ).hasMatch(clean)) {
    return null;
  }
  final title = clean.replaceAll(RegExp('[《》]'), '').trim();
  return canLookUpTitle(title) && title.length <= 40 ? title : null;
}

bool explicitSearch(String text) => spokenRequest(text)?.play == false;

bool spokenPlayback(String value) {
  final command = parseVoiceCommand(value);
  if (command != null) return command.action == VoiceAction.play || command.action == VoiceAction.resume;
  return spokenRequest(value)?.play ?? false;
}

bool exactSpokenTitle(Work w, String title) =>
    title.isNotEmpty &&
    [w.title, w.displayTitle, w.original, ...?w.online?.aliases].any((s) => _normalize(title) == _normalize(s));

/// Match by explicit season and episode number; specials and gaps have no ordinal fallback.
int? voiceEpisode(Work item, int season, int episode) {
  final t = item.online;
  if (t == null || episode <= 0 || season < 0) return null;
  final matches = <int>[];
  for (final (i, e) in t.episodes.indexed) {
    final slot = EpisodeInventory.numberOf(e.name);
    if (slot != null && slot.number == episode && (season == 0 || season == slot.season)) matches.add(i);
  }
  return matches.length == 1 ? matches.single : null;
}

// Only a complete, unique dated main edition may start directly. Split
// episodes, recaps and extras have no reliable chronological play order.
int? latestMainIssue(Work item, {DateTime? clock}) {
  final episodes = item.online?.episodes;
  if (episodes == null || episodes.isEmpty) return null;
  final now = clock ?? DateTime.now();
  final date = RegExp(r'(?<!\d)(20\d{2})[年./-]?(\d{2})[月./-]?(\d{2})(?!\d)');
  DateTime? newest;
  int? chosen;
  for (final (i, e) in episodes.indexed) {
    final name = normalizeMediaText(e.name);
    if (RegExp(r'加更|花絮|幕后|预告|先导|片段|纯享|彩蛋|精编|抢先|会员|番外|衍生|特辑|复盘|预热').hasMatch(name)) continue;
    final m = date.allMatches(name).singleOrNull;
    if (m == null) return null;
    final d = DateTime(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!));
    if (d.month != int.parse(m[2]!) || d.day != int.parse(m[3]!) || d.isAfter(now)) return null;
    if (newest != null && d.isBefore(newest)) continue;
    final parts = RegExp(r'[(（【\[]\s*[上中下]|[上中下](?:[)）】\]]|半|篇|集|期|部|$)|part\s*\d', caseSensitive: false);
    chosen = d == newest || parts.hasMatch(name) ? null : i;
    newest = d;
  }
  return chosen;
}

List<Work> resumableVoiceItems(LivingLibrary lib, {required bool yesterday, DateTime? clock}) {
  final now = clock ?? DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final prior = DateTime(now.year, now.month, now.day - 1);
  return lib.recent
      .where((w) {
        if (w.isMusic ||
            w.privatePath != null ||
            lib.hidden(w) ||
            lib.resolve(w) == null ||
            (lib.position(w) <= Duration.zero && !w.continuing) ||
            (w.online?.missingNext != null) ||
            (w.online?.nextSeason ?? false)) {
          return false;
        }
        if (!yesterday) return true;
        final seen = DateTime.fromMillisecondsSinceEpoch(lib.lastViewed(w));
        return !seen.isBefore(prior) && seen.isBefore(today);
      })
      .take(yesterday ? 3 : 1)
      .toList();
}
