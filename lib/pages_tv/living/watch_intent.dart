import 'cinema_catalog.dart';
import 'cinema_plan.dart';
import 'episode_inventory.dart';
import 'lan_cache.dart';
import 'library.dart';
import 'media_text.dart';
import 'naming_index.dart';
import 'vod_library.dart';
import 'voice_intent.dart';

enum WatchAction {
  saveReady,
  fillSeason,
  stopSeason,
  optimize,
  stopOptimize,
  prepareCloud,
  stopCloud,
  rescue,
  verify,
  cancel,
  switchReady,
  cache,
  next,
  automatic,
  stop,
  status,
}

final class WatchRequest {
  const WatchRequest(this.action, {this.count = 1, this.night = false, this.save = false});
  final bool save;
  final WatchAction action;
  final int count;
  final bool night;
}

/// Only a complete, imperative transcript can create a job. The remote voice
/// tool cannot choose a film, invent a season, or confer transfer permission.
WatchRequest? watchRequest(String input) {
  final text = spokenText(input).replaceAll(RegExp(r'[，,、\s]'), '');
  if (RegExp(r'^(?:缓存进度|准备好了吗|准备进度|找源进度|找到片源了吗|缓存好了吗)[？?]?$').hasMatch(text)) {
    return const WatchRequest(WatchAction.status);
  }
  if (text.isEmpty || text.length > 54 || RegExp(r'[?？]|有没有|能否|是否|可否|怎么|谁|为什么|或者|还是|(?:吗|么|呢|嘛)$').hasMatch(text)) {
    return null;
  }
  if (RegExp(r'^(?:这部剧|这部电影|这个|本片)?(?:不用再缓存了|不用缓存了|别再缓存了|停止缓存|取消缓存|关闭智能缓存)$').hasMatch(text)) {
    return const WatchRequest(WatchAction.stop);
  }
  if (text == '停止补齐这一季' || text == '停止补集') return const WatchRequest(WatchAction.stopSeason);
  if (text == '停止自动优选' || text == '关闭画质优选') return const WatchRequest(WatchAction.stopOptimize);
  if (text == '停止夸克自动转存') return const WatchRequest(WatchAction.stopCloud);
  if (RegExp(r'^(?:取消找源|取消寻找片源|别找了|不用再找了|停止找源)$').hasMatch(text)) return const WatchRequest(WatchAction.cancel);
  if (RegExp(r'不要|别(?!的片源)|取消|停止|不想|先等|不用|不要再|不需要|不准|不许|不是|不可以').hasMatch(text)) return null;
  var s = text
      .replaceFirst(RegExp(r'^(?:这个|这集|现在)?(?:太卡了|好卡|一直卡|卡得看不了|播不出来了?|看不了)?'), '')
      .replaceFirst(RegExp(r'^(?:请|麻烦)?你?(?:帮我|给我|替我|我要|我想)?'), '')
      .replaceFirst(RegExp(r'吧$'), '');
  if (RegExp(r'^(?:把)?这(?:一)?季(?:缺的|缺的剧集)?补齐$|^补齐这(?:一)?季$').hasMatch(s)) {
    return const WatchRequest(WatchAction.fillSeason);
  }
  if (s == '开启画质优选' || s == '这部剧自动优选画质') return const WatchRequest(WatchAction.optimize);
  if (s == '保存到夸克' || s == '保存这个版本到夸克') return const WatchRequest(WatchAction.saveReady);
  if (s == '以后这部自动存到夸克') return const WatchRequest(WatchAction.prepareCloud);
  if (RegExp(r'^(?:切到|换成|切换到|换到|播放)(?:刚刚?|已经)?(?:准备好|找到|缓存好)的(?:版本|片源)?$').hasMatch(s)) {
    return const WatchRequest(WatchAction.switchReady);
  }
  if (RegExp(
    r'^(?:去)?(?:找|搜|寻找|搜索)(?:一?下|到|找)?(?:一?个|一?份)?(?:更好|更快|更稳定|稳定|流畅|能看|能播|其他|别|夸克(?:网盘)?)(?:的)?(?:版|版本|片源|资源|线路)?(?:准备好了告诉我|找到了?告诉我|找到后提醒我|并?保存下来)?$',
  ).hasMatch(s)) {
    return WatchRequest(WatchAction.rescue, save: s.endsWith('保存下来'));
  }
  if (RegExp(r'^只(?:查|找|验证)(?:一下)?(?:夸克|备用)(?:的)?(?:片源|资源|版本)$').hasMatch(s)) {
    return const WatchRequest(WatchAction.verify);
  }
  final night = s.startsWith('今晚') || s.startsWith('夜间') || s.startsWith('晚上');
  s = s.replaceFirst(RegExp(r'^(?:今晚|夜间|晚上)?(?:帮我|给我|替我)?(?:把)?(?:这部剧|这部电影|这部片子|这个|这集|本片)?(?:帮我|给我|替我)?'), '');
  final n = RegExp(r'^(?:提前)?(?:缓存|下载|准备)(?:接下来|后面|后续|下)(?:的)?([一二两三四五六七八九十]|10|[1-9])?集$').firstMatch(s);
  if (n != null) {
    final number = n[1] ?? '一';
    return WatchRequest(WatchAction.next, count: int.tryParse(number) ?? mediaOrdinal(number) ?? 1, night: night);
  }
  if (s == '自动转存这部剧的夸克版本' || s == '开启夸克自动转存') return const WatchRequest(WatchAction.prepareCloud);
  if (RegExp(r'^(?:开启智能缓存|智能缓存后续剧集|自动缓存后续剧集|提前准备好)$').hasMatch(s)) {
    return WatchRequest(WatchAction.automatic, night: night);
  }
  if (RegExp(r'^(?:提前)?(?:下载|缓存|准备)(?:好|一下|下来|这一集|这部电影|这集)?(?:周末看|稍后看|明天看)?$').hasMatch(s)) {
    return WatchRequest(WatchAction.cache, night: night);
  }
  return null;
}

({int season, int episode})? mediaSlot(Work w, int index) {
  final t = w.online;
  if (t == null || index < 0 || index >= t.episodes.length) return null;
  if (!t.series) return (season: 0, episode: 0);
  final p = EpisodeInventory.numberOf(t.episodes[index].name);
  if (p == null || p.season <= 0 || p.number <= 0 || voiceEpisode(w, p.season, p.number) != index) return null;
  return (season: p.season, episode: p.number);
}

final _keys = Expando<(String, String)>();
String viewingKey(Work w) {
  final title = w.online!;
  final identity = CinemaProjection.keyOf(title);
  final known = _keys[title];
  if (known != null && known.$1 == identity) return known.$2;
  final key = tag([identity, title.series]);
  _keys[title] = (identity, key);
  return key;
}

// Scoped to a household member and the complete work, never an episode or source.
String cacheWork(String scope, Work work) => tag(['work31', scope, viewingKey(work)]);

String cacheKey(String scope, Work w, int i, int r) {
  final item = w.online!.episodes[i], route = item.routes[r];
  final slot = mediaSlot(w, i);
  return tag([
    'media29',
    scope,
    viewingKey(w),
    slot?.season,
    slot?.episode,
    episodeEdition(item, r),
    route.sourceId,
    route.name,
    route.url,
  ]);
}

List<int> cacheRoutes(VodEpisode e, {int? preferred}) {
  final selected = preferred ?? e.route;
  if (selected < 0 || selected >= e.routes.length) return const [];
  return [
    for (final r in <int>{selected, if (!e.pinned) ...List.generate(e.routes.length, (i) => i)})
      if (episodeEdition(e, r) == episodeEdition(e, selected) && LanCache.publicMedia(e.routes[r].url)) r,
  ];
}

/// The raw private identifier never leaves the TV. This only selects the
/// local file slot; _queue requires a fresh, independent download lease.
List<int> preparationRoutes(VodEpisode ep) {
  if (ep.route < 0 || ep.route >= ep.routes.length) return const [];
  final source = ep.routes[ep.route];
  final files = <int>[
    for (final r in <int>{ep.route, if (!ep.pinned) ...List.generate(ep.routes.length, (i) => i)})
      if (ep.routes[r].url.startsWith('private:q.') &&
          (!source.url.startsWith('private:q.') || r == ep.route) &&
          episodeEdition(ep, r) == episodeEdition(ep, ep.route))
        r,
  ];
  return [...files.take(1), ...cacheRoutes(ep)];
}

List<int> upcoming(Work w, int start, int count, {bool next = false}) {
  final t = w.online;
  if (t == null || start < 0 || start >= t.episodes.length) return [];
  final result = <int>[];
  for (int i = start; i < t.episodes.length && result.length < count.clamp(0, 10); i++) {
    if (mediaSlot(w, i) == null || i > start && !t.canAdvance(i - 1)) break;
    if (i == start && next) continue;
    if (i > start && t.episodes[i].watched) continue;
    result.add(i);
  }
  return result;
}

int prefetchDepth(
  Duration position,
  Duration total,
  Duration ahead,
  bool starving, {
  bool unstable = false,
  bool shortDrama = false,
}) {
  // Only one adjacent episode; this never grants NAS write authority.
  if (shortDrama) {
    return !starving &&
            position.inSeconds >= 15 &&
            total.inSeconds >= 30 &&
            position < total &&
            position.inSeconds * 3 >= total.inSeconds &&
            ahead.inSeconds >= 15
        ? 1
        : 0;
  }
  // One early episode on an already authorized fragile series. Wait until
  // playback has recovered, never compete with a starved foreground.
  if (unstable &&
      !starving &&
      position.inSeconds >= 90 &&
      total > Duration.zero &&
      ahead.inSeconds >= 30 &&
      position.inSeconds < 300) {
    return 1;
  }
  if (starving || position.inSeconds < 300 || total <= Duration.zero || ahead.inSeconds < 20) return 0;
  if (position.inSeconds * 5 >= total.inSeconds * 3) return 2;
  return position.inSeconds * 5 >= total.inSeconds ? 1 : 0;
}

// Count separate stalls after progress, never the callbacks in a single stall.
final class BufferPressure {
  (int, int)? route;
  bool low = false;
  int? first;
  bool record(int episode, int variant, bool starving, int now) {
    if (route != (episode, variant)) {
      route = (episode, variant);
      first = null;
      low = false;
    }
    final start = starving && !low;
    low = starving;
    if (!start) return false;
    final then = first;
    if (then == null || now - then > 600 || then > now) {
      first = now;
      return false;
    }
    if (now - then < 5) return false;
    first = null;
    return true;
  }
}
