import 'media_text.dart' show mediaOrdinal;
import 'video_source.dart';

enum VideoAction {
  drama,
  dramaPlay,
  dramaResume,
  open,
  accounts,
  find,
  author,
  latest,
  enqueueLatest,
  later,
  save,
  choose,
  related,
  following,
  history,
  queue,
  favorites,
  popular,
}

class VideoIntent {
  const VideoIntent(this.action, {this.query = '', this.index = 0, this.batch, this.service = ''});
  final VideoAction action;
  final String query, service;
  final int index;
  final VideoBatch? batch;
}

VideoIntent? videoIntent(String raw, {bool inVideo = false, bool inDrama = false}) {
  final text = raw.trim().replaceAll(RegExp(r'[\s，。！、,!?？“”《》]+'), '').replaceFirst(RegExp(r'^(?:请|帮我|给我|我想|麻烦)+'), '');
  if ((inDrama || text.contains('短剧')) &&
      text.length <= 70 &&
      !RegExp('不|别|取消|关闭|退出|删除|移除|停止|B站|哔哩|油管|youtube', caseSensitive: false).hasMatch(text)) {
    if (RegExp(r'^(?:接着看|继续看|续播|继续播放|接着播放)(?:上次的?)?(?:短剧)?$').hasMatch(text)) {
      return const VideoIntent(VideoAction.dramaResume);
    }
    final pattern = RegExp(
      r'^(打开|切换到?|进入|去|看看|播放|放一下|放|我要看|看|搜一下|搜索|搜|找一下|找)?(?:视频区|视频)?(?:里的?)?(?:微|AI|ai|红果)?短剧(.*)$',
    ).firstMatch(text);
    final direct = RegExp(r'^(播放|跳到|切到|放|看|第)(.*)$').firstMatch(text);
    if (pattern != null || (inDrama && direct != null)) {
      final play = pattern == null || const {'播放', '放一下', '放', '我要看', '看'}.contains(pattern[1]);
      var q = (pattern?[2] ?? (direct![1] == '第' ? text : direct[2]!)).replaceFirst(
        RegExp(r'^(?:里|的|中|播放|搜索|搜|看)+'),
        '',
      );
      final tail = RegExp(r'第([零〇一二两三四五六七八九十百0-9]+)[集话]$').firstMatch(q);
      final index = tail == null ? 0 : (mediaOrdinal(tail[1]) ?? 0);
      if (tail != null) {
        if (index < 1 || index > 500) return null;
        q = q.substring(0, tail.start);
      }
      return VideoIntent(
        (play && (q.isNotEmpty || inDrama)) || index > 0 ? VideoAction.dramaPlay : VideoAction.drama,
        query: q,
        index: index,
      );
    }
  }
  final yt = RegExp(r'youtube|油管|优兔', caseSensitive: false);
  final bili = RegExp(r'哔哩哔哩|哔哩|bilibili|B站|哔站|逼站', caseSensitive: false);
  final hasYt = yt.hasMatch(raw);
  if (hasYt && bili.hasMatch(raw)) return null;
  final normalized = hasYt ? raw.replaceAll(yt, 'B站').replaceFirst(RegExp(r'切换到?B站$'), '打开B站') : raw;
  final intent = _parseVideo(normalized, inVideo: inVideo);
  if (intent == null) return null;
  var query = intent.query;
  if (query.isNotEmpty && RegExp(r'[a-zA-Z]').hasMatch(query)) {
    final match = RegExp(query.split('').map(RegExp.escape).join(r'\s*'), caseSensitive: false).firstMatch(raw);
    if (match != null) query = match.group(0)!.trim();
  }
  return VideoIntent(
    intent.action,
    index: intent.index,
    query: query,
    service:
        hasYt
            ? 'youtube'
            : bili.hasMatch(raw)
            ? 'bili'
            : '',
  );
}

VideoIntent? _parseVideo(String raw, {bool inVideo = false}) {
  var s = raw.trim().replaceAll(RegExp(r'[\s，。！、,!?？“”《》]+'), '');
  if (s.isEmpty ||
      s.length > 96 ||
      RegExp('不要|不想|别|不用|取消|不看|不要再|别给|别帮|不是|不用了|先不|不需要|不必|不要把|不加入|不收藏|不播放|不打开|不搜|删除|移除|不加|不保存').hasMatch(s)) {
    return null;
  }
  final brand = RegExp(r'哔哩哔哩|哔哩|bilibili|B站|哔站|逼站', caseSensitive: false);
  final named = brand.hasMatch(s);
  final creator = RegExp(r'up主|阿婆主|创作者', caseSensitive: false);
  final requestedVideos = RegExp(r'^(请|帮我|给我|我想)*(搜|找|查|看|推荐).+视频$').hasMatch(s);
  if (!inVideo && !named && !creator.hasMatch(s) && !s.contains('视频区') && !s.contains('视频流') && !requestedVideos) {
    return null;
  }
  s = s
      .replaceAll(brand, '')
      .replaceAll(RegExp('视频区|视频流'), '')
      .replaceFirst(RegExp(r'^(?:请|能不能|麻烦|帮我|给我|替我|我想|去|在|用|上|的|到)+'), '');
  if ((inVideo || named) &&
      RegExp(
        r'^(?:(?:切换|换个|换|添加|管理|登录|打开|选择|更换)(?:一下)?的?(?:一个)?(?:账号|帐号|用户)|(?:账号|帐号)(?:切换|管理)|登录|扫码登录)$',
      ).hasMatch(s)) {
    return const VideoIntent(VideoAction.accounts);
  }
  final enqueue = RegExp(
    r'^(?:把|将)?(?:这个|这位|当前)(?:up主|阿婆主|创作者)的?最新的?([一二两三四五六七八九十0-9]+)(?:期|条|个)(?:视频)?(?:加入|添加到|放到|加到)(?:我的)?稍后(?:再)?看$',
    caseSensitive: false,
  ).firstMatch(s);
  if (enqueue != null) {
    final n = mediaOrdinal(enqueue[1]) ?? 0;
    return inVideo && n > 0 && n <= 10 ? VideoIntent(VideoAction.enqueueLatest, index: n) : null;
  }
  if ((inVideo || named) && RegExp(r'^(?:打开|进入)?(?:我的)?播放列表$').hasMatch(s)) {
    return const VideoIntent(VideoAction.favorites);
  }
  final cleaned = s.replaceFirst(RegExp(r'^(?:打开|进入|播放|看看|看一下|看|找一下|找一找|找几个|搜一下|搜索一下|查找|搜索|搜|找|查|一下|关于|的)+'), '');
  if (cleaned.isEmpty || cleaned == '视频' || cleaned == '首页' || cleaned == '精选') {
    return const VideoIntent(VideoAction.open);
  }
  if (RegExp(r'^(热门|热门视频|排行榜)$').hasMatch(cleaned)) return const VideoIntent(VideoAction.popular);
  if (RegExp(r'^(我的)?(关注|订阅|订阅频道|关注动态|关注的更新|动态)$').hasMatch(cleaned)) return const VideoIntent(VideoAction.following);
  if (RegExp(r'^(我的)?(历史|观看历史|历史记录|播放记录)$').hasMatch(cleaned)) return const VideoIntent(VideoAction.history);
  if (RegExp(r'^(我的)?(收藏|播放列表|收藏夹|我的收藏夹)$').hasMatch(cleaned)) return const VideoIntent(VideoAction.favorites);
  if (RegExp(r'^(我的)?(稍后看|稍后再看)(列表)?$').hasMatch(cleaned)) return const VideoIntent(VideoAction.queue);
  if (inVideo && RegExp(r'^(?:把|将)?(?:这个|当前|这条|它)?(?:视频)?(?:加入|加到|放到|添加到|保存到)(?:我的)?稍后(?:再)?看$').hasMatch(s)) {
    return const VideoIntent(VideoAction.later);
  }
  if (inVideo && RegExp(r'^(?:帮我)?(?:收藏这个视频|收藏它|收藏这条|把这个视频加入收藏夹|收藏这个)$').hasMatch(s)) {
    return const VideoIntent(VideoAction.save);
  }
  if (inVideo && RegExp(r'^(?:相关视频|类似的视频|更多这样的|相关推荐)$').hasMatch(cleaned)) {
    return const VideoIntent(VideoAction.related);
  }
  final nth = RegExp(r'^(?:第)([零一二三四五六七八九十两0-9]+)(?:个|条)(?:视频)?$').firstMatch(cleaned);
  if (nth != null) {
    final value = mediaOrdinal(nth[1]) ?? 0;
    return value > 0 && value <= 100 ? VideoIntent(VideoAction.choose, index: value) : null;
  }
  final latest = RegExp('最新|最近更新|最近发布|最新一期|新投稿').hasMatch(cleaned);
  if (creator.hasMatch(cleaned) || latest) {
    final who = cleaned
        .split(RegExp(r'最新|最近更新|最近发布|新投稿'))
        .first
        .replaceAll(creator, '')
        .replaceAll(RegExp(r'(?:的|主页|空间|投稿|视频)+$'), '');
    if (['', '这位', '这名', '这个', '这', '他', '她', '当前'].contains(who)) {
      return inVideo ? VideoIntent(latest ? VideoAction.latest : VideoAction.author) : null;
    }
    return VideoIntent(latest ? VideoAction.latest : VideoAction.author, query: who);
  }
  if (!named && !RegExp(r'搜|找|视频|查').hasMatch(s)) return null;
  final query = cleaned.replaceAll(RegExp(r'(?:的)?视频$'), '');
  if (query.isEmpty) return null;
  return VideoIntent(VideoAction.find, query: query);
}
