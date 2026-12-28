import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart';

import 'agent_client.dart';
import 'naming_index.dart' show NamingIndex;
import 'trial.dart';

part 'bili_video.dart';
part 'ai_shorts.dart';
part 'hongguo_video.dart';
part 'video_vault.dart';
part 'youtube_link.dart';
part 'youtube_video.dart';

typedef VideoMap = Map<String, dynamic>;
VideoMap _map(dynamic v) => v is VideoMap ? v : const {};
Iterable<VideoMap> _rows(dynamic v) => v is List ? v.whereType<VideoMap>() : const [];
int _num(dynamic value) => int.tryParse('$value') ?? 0;
String _text(dynamic v) =>
    v is String
        ? v
            .trim()
            .replaceAll(RegExp(r'<[^>]*>'), '')
            .replaceAll('&amp;', '&')
            .replaceAll('&quot;', '"')
            .replaceAll('&#39;', "'")
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
        : '';
int _duration(dynamic v) => '$v'.split(':').fold(0, (s, a) => s * 60 + _num(a));

enum VideoError implements Exception {
  offline('连接失败，按确定重试'),
  pins('精选最多置顶五个频道，请先取消一个'),
  proxy('电脑未能连接 YouTube，按确定重试'),
  pairDenied('电脑未授权视频服务，请检查配对设置'),
  slow('YouTube 响应超时，按确定重试'),
  busy('YouTube 暂时繁忙，请稍后重试'),
  embedConfig('YouTube 未识别播放器，请重新打开视频'),
  embedBlocked('YouTube 未允许自动播放，按确定播放'),
  computer('请连接已配对的电脑并启动视频服务'),
  oauth('电脑尚未配置 YouTube 电视授权'),
  quota('YouTube 今日请求额度已用完'),
  authorize('请先添加 YouTube 账号'),
  noEmbed('此视频不支持在电视内播放'),
  refused('Google 授权未通过，请重新登录'),
  blocked('哔哩哔哩暂时限制了访问，请稍后再试'),
  signedOut('请重新扫码登录'),
  expired('二维码已过期，按确定刷新'),
  mismatch('扫码账号不一致，请用原账号重新扫码'),
  limit('最多保存 10 个账号，请先移除一个'),
  cancelled('已取消'),
  shortSource('请先为当前成员启用短剧片源'),
  shortMissing('暂时没有找到匹配的完整版本'),
  shortCombined('此版本是连续正片，无法按集跳转'),
  denied('当前账号没有播放权限'),
  removed('视频已下架或无法访问'),
  invalid('视频资料暂不可用'),
  storage('无法保存到电视，请稍后重试'),
  unsupported('此视频暂不支持电视播放'),
  uncertain('同步结果待确认，请刷新后查看'),
  folder('请先在哔哩哔哩创建收藏夹');

  const VideoError(this.message);
  // Stable Trial codes. Never log service response bodies, titles or account IDs.
  int get logReason => switch (this) {
    computer => 1,
    proxy => 2,
    slow => 3,
    busy => 4,
    quota => 5,
    authorize || oauth => 6,
    signedOut || expired => 7,
    denied || refused => 8,
    removed => 9,
    noEmbed => 10,
    invalid => 11,
    embedConfig => 12,
    embedBlocked => 13,
    offline => 14,
    unsupported => 15,
    cancelled => 16,
    pairDenied => 17,
    _ => 0,
  };

  static VideoError embedded(int code) => switch (code) {
    101 || 150 => noEmbed,
    100 => removed,
    153 => embedConfig,
    -3 => slow,
    -5 => embedBlocked,
    -2 || -4 || 5 => unsupported,
    2 => invalid,
    _ => offline,
  };
  final String message;
  static VideoError of(Object error) => error is VideoError ? error : offline;
}

enum VideoLane { featured, popular, following, later, saved, history, creator, search, related, comics, liveDrama }

class VideoAuthor {
  const VideoAuthor(this.id, this.name, [this.avatar = '', this.channel = '']);
  final int id;
  final String name, avatar, channel;
}

class VideoPost {
  const VideoPost({
    required this.service,
    required this.id,
    required this.aid,
    required this.title,
    required this.author,
    this.cover = '',
    this.description = '',
    this.seconds = 0,
    this.views = 0,
    this.published = 0,
    this.parts = const [],
    this.siblings = const [],
    this.episodeCount = 0,
    this.available = 0,
    this.collection = '',
    this.fetched = 0,
  });
  final String service, id, title, cover, description, collection;
  final int aid, seconds, views, published, fetched, episodeCount, available;
  final VideoAuthor author;
  final List<VideoPart> parts;
  final List<VideoPost> siblings;
  String get key => '$service:$id';
}

class VideoPart {
  const VideoPart(this.id, this.title, this.seconds, {this.publicId = ''});
  final String publicId;
  final int id, seconds;
  final String title;
}

class VideoMark {
  const VideoMark(this.post, this.cid, this.position, this.total, this.at);
  final VideoPost post;
  final int cid, position, total, at;
  bool get finished => position < 0 || (total > 0 && position >= total - 2);
  double get fraction =>
      finished
          ? 1
          : total > 0
          ? (position / total).clamp(0.0, 1.0)
          : 0;
  Duration get resume => finished ? Duration.zero : Duration(seconds: position);
}

class VideoBatch {
  const VideoBatch(this.posts, {this.next = '', this.marks = const []});
  final List<VideoPost> posts;
  final List<VideoMark> marks;
  final String next;
}

class VideoSession {
  const VideoSession(this.uid, this.name, this._cookies, {this.avatar = ''});
  final int uid;
  final String name, avatar;
  final Map<String, String> _cookies;
  String get key => uid.toString();
  bool get google => false;

  bool get _valid =>
      uid > 0 &&
      name.trim().isNotEmpty &&
      _cookies.containsKey('SESSDATA') &&
      _cookies.containsKey('bili_jct') &&
      (!_cookies.containsKey('DedeUserID') || _cookies['DedeUserID'] == uid.toString()) &&
      _cookies.entries.every((e) => BiliVideo._cookie(e.key, e.value));
}

class VideoQr {
  VideoQr(this.url, this._id, {this.code = '', this.expiry = 180, this.interval = 1900});
  final String code;
  final int expiry;
  int interval;
  final String url, _id;
  final age = Stopwatch()..start();
  VideoSession? _pending;
  VideoMap? _grant;
  bool scanned = false;
  bool cancelled = false;
  void cancel() {
    cancelled = true;
    _pending = null;
    _grant = null;
  }
}

class VideoStream {
  const VideoStream(
    this.urls,
    this.level,
    this.qualities,
    this.headers, {
    this.previousCid = 0,
    this.previousSeconds = 0,
  });
  final List<String> urls;
  final int level, previousCid, previousSeconds;
  final Map<int, String> qualities;
  final Map<String, String> headers;
}

abstract interface class VideoSource {
  String get service;
  Future<VideoQr> login();
  Future<VideoSession?> poll(VideoQr code);
  Future<VideoSession> verify(VideoSession session);
  Future<VideoBatch> load(
    VideoLane lane,
    VideoSession? account, {
    String cursor = '',
    String query = '',
    VideoAuthor? author,
    VideoPost? post,
  });
  Future<VideoPost> detail(VideoPost post, VideoSession? account);
  Future<VideoStream> resolve(VideoPost post, VideoPart part, VideoSession? account, int quality);
  Future<void> later(VideoSession account, VideoPost post, bool add);
  Future<void> save(VideoSession account, VideoPost post, bool add);
  Future<void> history(VideoSession account, VideoMark mark);
  void close();
}

Future<T> _observed<T>(String event, Future<T> Function() work) async {
  final span = Trial.start('video', event);
  try {
    final result = await work();
    span.end(status: result is VideoBatch && result.posts.isEmpty ? 'skip' : 'ok');
    return result;
  } catch (e) {
    span.end(
      status:
          e == VideoError.cancelled
              ? 'cancel'
              : e == VideoError.uncertain
              ? 'warn'
              : e == VideoError.slow
              ? 'timeout'
              : Trial.failure(e),
      metrics: e is VideoError ? {'reason': e.logReason} : null,
    );
    rethrow;
  }
}

/// Cursors belong to one section and account. Refresh replaces only after success.
class VideoShelf {
  VideoShelf(this.lane, {this.query = '', this.author, this.post});
  final VideoLane lane;
  final String query;
  final VideoAuthor? author;
  final VideoPost? post;
  List<VideoPost> items = const [];
  String cursor = '';
  bool busy = false, loaded = false;
  VideoError? error;
  int index = 0;
  int _revision = 0;
  VideoPost? get current => items.elementAtOrNull(index);
  void cancel() {
    _revision++;
    busy = false;
  }

  Future<void> more(
    VideoSource source,
    VideoSession? session, {
    required bool Function() valid,
    bool refresh = false,
    void Function(List<VideoMark>)? merge,
    Future<VideoBatch> Function(String)? feed,
  }) async {
    if (busy || !refresh && loaded && cursor.isEmpty) return;
    busy = true;
    error = null;
    final token = ++_revision;
    try {
      final next =
          feed != null
              ? await feed(refresh ? '' : cursor)
              : await source.load(
                lane,
                session,
                cursor: refresh ? '' : cursor,
                query: query,
                author: author,
                post: post,
              );
      if (token != _revision || !valid()) return;
      final key = current?.key;
      final merged = {
        for (final v in items)
          if (!refresh) v.key: v,
      };
      final before = merged.length;
      for (final v in next.posts) {
        merged.putIfAbsent(v.key, () => v);
      }
      items = merged.values.toList();
      cursor = next.next == cursor && !refresh || merged.length == before && next.posts.isNotEmpty ? '' : next.next;
      index = items.isEmpty ? 0 : items.indexWhere((v) => v.key == key);
      if (index < 0) index = 0;
      loaded = true;
      merge?.call(next.marks);
    } catch (e) {
      if (token == _revision && valid()) error = VideoError.of(e);
    } finally {
      if (token == _revision) busy = false;
    }
  }
}
