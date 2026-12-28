import 'agent_search.dart';
import 'media_text.dart';
import 'naming_index.dart' show Data;
import 'voice_intent.dart';

/// No write permission is taken from provider parameters or recognized partials.
/// This type describes one work, not a collection, follow or download policy.
final class VoiceAcquisition {
  const VoiceAcquisition(
    this.query, {
    this.season = 0,
    this.episode = 0,
    this.year = 0,
    this.kind = '',
    this.index = 0,
  });
  final String query, kind;
  final int year, season, episode, index;
  static const _digits = '[零〇一二两三四五六七八九十百0-9]+';
  static final _slot = RegExp('(?:第($_digits)季)?(?:第($_digits)[集话])?\$');
  static final _selector = RegExp('^(?:就|选择?|要|把)?第($_digits)(?:个|部|项|条)\$');
  static final _destination = RegExp(
    r'(?:转存|保存|存|放|收|下载|添加)(?:一下|下来)?(?:到|至|进|在|入|去)?(?:我的?)?夸克(?:网盘|云盘)?(?:里面|里|上|中)?$',
  );
  static final _blocked = RegExp(
    r'[?？]|不能|不许|不必|不准|不要|不用|不想|不需|不希望|不要再|别再|拒绝|不是|别(?:找|帮|给|把|存|转|放|保|下)|不存|不保存|不转存|没让|并非|仅搜|只查|只搜|只找|取消|停止|先等|等等|能否|可否|能不能|可以|是否|怎么|如何|如果|假如|假设|例如|比如|说了|他说|她说|你说|我说|这句话|台词|能帮|有没有|或者|还是|吗|么$|呢$|假装|为什么|教我|我问|想问|试问|全季|全集|几集|所有|整季|整部剧|最新一?[集期]|一整季|一到|各存|打包|批量|全都|都存|账号|密码|手机号|验证码|相册|文件夹|分享链接|https?[:/]|链接|本地文件|私密|[\\/]|[0-9]{7,}',
  );
  static String clean(String input) => spokenText(simplifiedMedia(normalizeMediaText(input)))
      .replaceAll(RegExp(r'(?<=[\u3400-\u9fff])\s+|\s+(?=[\u3400-\u9fff])'), '')
      .replaceAll(RegExp(r'[,，。!！、]'), '')
      .replaceFirst(RegExp(r'(?:吧|啊|谢谢你?)$'), '');
  static bool mentionsWrite(String input) => input.contains('夸克') && RegExp('存|放到|放进|下载|添加到').hasMatch(input);
  static VoiceAcquisition? parse(String raw) {
    if (raw.length > 240) return null;
    final text = clean(raw);
    if (_blocked.hasMatch(text)) return null;
    final suffix = _destination.firstMatch(text);
    if (suffix == null) return null;
    var subject =
        text
            .substring(0, suffix.start)
            .replaceFirst(
              RegExp(
                r'^(?:你好|千问|小千|小问|嗯|呃)*(?:请|麻烦)?(?:你(?=帮|给|把|找|去|搜))?(?:帮我|替我|给我|我要|我想|帮忙)?(?:去|先)?(?:(?:搜一搜|找一找|搜索|寻找|查找|搜搜|找找|搜|找|查)(?:一下|下)?(?:个|一个|一部|部)?(?:资源|片源)?)?(?:把|将)?',
              ),
              '',
            )
            .replaceFirst(
              RegExp(
                r'(?:(?:的?(?:片源|资源|正片)|找出来|找到后|找到以后|找到了|找到|并且|然后|接着|再|直接|帮我|给我|并|把(?:这个|它|这部片子)|将它|并把|资源找到|下来))+$',
              ),
              '',
            )
            .trim();
    if (subject.contains('夸克') ||
        RegExp(
          r'网盘|云盘|转存|保存|口令|文件|通知|微信|短信|聊天|联系人|隐私|电脑上|手机上|本地|硬盘|相片|照片|地址|重复|每次|自动|以后|追更|监控|多个|两部|几部|分别|还要|顺便|还有一部|也要|以及|加上|》.{0,8}《|[;+&]',
        ).hasMatch(subject)) {
      return null;
    }
    final slot = _slot.firstMatch(subject)!;
    final season = slot[1] == null ? 0 : mediaOrdinal(slot[1]) ?? -1;
    final episode = slot[2] == null ? 0 : mediaOrdinal(slot[2]) ?? -1;
    if (season < 0 ||
        episode < 0 ||
        season > 999 ||
        episode > 9999 ||
        slot[1] != null && season == 0 ||
        slot[2] != null && episode == 0) {
      return null;
    }
    subject = subject.substring(0, slot.start).replaceFirst(RegExp(r'的$'), '');
    if (RegExp('第$_digits[话集季期]|[0-9一二三四五六七八九十]到[0-9一二三四五六七八九十]|[sS][0-9]+[eE][0-9]+').hasMatch(subject)) return null;
    final pick = _selector.firstMatch(subject);
    if (pick != null) {
      final n = mediaOrdinal(pick[1]) ?? 0;
      return n >= 1 && n <= 5 ? VoiceAcquisition('', index: n, season: season, episode: episode) : null;
    }
    if (RegExp(r'^(?:这(?:个|一?部(?:电影|剧|影片)?)|它|本片|这集|当前这部|这一集|刚才那部|这部片子|这个版本)?$').hasMatch(subject)) {
      return VoiceAcquisition('', season: season, episode: episode);
    }
    final y = RegExp(r'^((?:19|20)\d\d)(?:年(?:的|版)?|版)').firstMatch(subject);
    if (y != null) subject = subject.substring(y.end);
    var kind = season > 0 || episode > 0 ? 'series' : '';
    final prefix = RegExp(r'^(电影|电视剧|剧集|网剧)(?:名叫|叫做?)?').firstMatch(subject);
    if (prefix != null && prefix.end < subject.length) {
      if (prefix[1] == '电影' && kind == 'series') return null;
      kind = prefix[1] == '电影' ? 'movie' : 'series';
      subject = subject.substring(prefix.end);
    }
    if (RegExp(r'^《[^《》]+》$').hasMatch(subject)) subject = subject.substring(1, subject.length - 1);
    if (!validMovieInput(subject) ||
        RegExp(r'^(?:什么|某部|一部|那部|电影|片子|其他|一个|那个|剧集|电视剧|资源|找|它们|这些|全部|都|一份|电影资源|这几部)$').hasMatch(subject)) {
      return null;
    }
    return VoiceAcquisition(
      subject,
      year: y == null ? 0 : int.parse(y[1]!),
      kind: kind,
      season: season,
      episode: episode,
    );
  }

  Data get lookup {
    final hints = movieRequest(query);
    final descriptive = RegExp(
      r'讲述|讲的|讲了|有个|那[个部]|关于|记得|最后|剧情|主演|饰演|导演|片子|影片|演员|好像|里面|在.{1,16}(?:上|里)|[的一]部|的人|的电影|的电视剧|靠.{1,8}活',
    ).hasMatch(query);
    return {
      ...?hints,
      'query': query,
      if (hints == null && (descriptive || query.length > 16)) 'mode': 'clues',
      if (year > 0) ...{'since': year, 'until': year},
      if (kind.isNotEmpty) 'kind': kind,
    };
  }

  bool accepts(TitleHint hint) =>
      (year == 0 || hint.year == year) &&
      (kind.isEmpty || hint.series == (kind == 'series')) &&
      (hint.series || season == 0 && episode == 0);

  /// Never auto-select from a list, a ranking, a fuzzy spelling, or just a
  /// provider's confidence. Require two independent details in the synopsis.
  bool unambiguous(TitleHint hint) {
    if (hint.key.isEmpty || !accepts(hint)) return false;
    String norm(String s) => simplifiedMedia(s).toLowerCase().replaceAll(RegExp(r'[《》\s，,。·]'), '');
    final text = norm(query);
    if ([hint.title, ...hint.aliases].any((name) => norm(name) == text)) return true;
    if (lookup['mode'] != 'clues' || RegExp(r'推荐|随便|类似|几部|任选|高分').hasMatch(text)) return false;
    final story = norm(hint.summary);
    final evidence = <String>{};
    final generic = RegExp(
      '一个|影片|片子|电影|故事|剧情|里面|最后|之后|那个|那部|后来|开始|一部|男人|女人|孩子|好像|记得|关于|为了|讲述|讲的|主演|主角|有个|发现|然后|一起|自己|独自|一直|世界|生活|突然|的|了|这个|他们|一个人|小时|出来|什么|这是|最后|有人|和|他们|没有|[这那在有着把很就他她们也为来去过到是]',
    );
    for (var i = 0; i + 1 < text.length; i++) {
      final token = text.substring(i, i + 2);
      if (!RegExp(r'^[\u3400-\u9fff]{2}$').hasMatch(token) || generic.hasMatch(token) || !story.contains(token)) {
        continue;
      }
      if (evidence.any((w) => w.contains(token[0]) || w.contains(token[1]))) continue;
      evidence.add(token);
      i++;
    }
    return evidence.length >= 2;
  }
}
