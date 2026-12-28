import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show StringCharacters;

import 'login_scope.dart';
import 'music_library.dart';
import 'music_lyrics.dart';
import 'music_pad.dart';
import 'trial.dart';

typedef MusicMap = Map<String, dynamic>;
List<MusicMap> _rows(dynamic value) => value is List ? value.whereType<MusicMap>().toList() : [];
MusicMap _object(dynamic value) => value is MusicMap ? value : {};
int _number(dynamic v, [int fallback = 0]) => v is int ? v : int.tryParse('$v') ?? fallback;
String _name(dynamic v) =>
    v is String ? v.replaceAll(RegExp(r'[\x00-\x1f]'), '').trim().characters.take(160).toString() : '';

enum MusicFault implements Exception {
  offline('连接不稳定，按确定重试'),
  challenge('网易云要求安全验证，请在官方客户端检查账号'),
  refused('这次授权未通过，请在网易云音乐 App 检查登录提示'),
  website('网易云登录页打开失败，请重试'),
  websiteTimeout('登录窗口响应超时'),
  connectTimeout('连接网易云音乐超时'),
  pageTimeout('网易云登录页加载超时'),
  scriptTimeout('扫码页未能完成加载'),
  formTimeout('网易云尚未显示二维码'),
  connectError('无法连接网易云音乐，请检查网络'),
  secureError('无法与网易云音乐建立安全连接'),
  pending('尚未收到完整授权'),
  unavailable('网易云暂时无法确认登录'),
  expired('登录已失效，请重新登录'),
  restricted('当前账号暂时无法使用此服务'),
  busy('请求过于频繁，请稍后再试'),
  invalid('资料暂不可用，按确定重试'),
  noGrant('未收到登录授权，请刷新二维码'),
  denied('这首歌已不可用'),
  storage('音乐记录读写失败，请重试'),
  cancelled('已取消'),
  different('登录账号不一致，原账号已保留');

  const MusicFault(this.message);
  final String message;
  static MusicFault of(Object e) => e is MusicFault ? e : offline;
  static MusicFault auth(Object e) => switch (e) {
    final MusicFault f => f,
    TimeoutException() || IOException() => offline,
    _ => unavailable,
  };
  bool get resumable => this == offline || this == pending || this == unavailable || this == busy;
  bool get webTimeout => switch (this) {
    websiteTimeout || connectTimeout || pageTimeout || scriptTimeout || formTimeout => true,
    _ => false,
  };
  bool get reopen => webTimeout || this == website || this == connectError || this == secureError;
}

String? musicImage(dynamic value) {
  final u = value is String ? Uri.tryParse(value) : null;
  if (u == null ||
      !{'http', 'https'}.contains(u.scheme) ||
      u.userInfo.isNotEmpty ||
      u.hasPort ||
      !u.host.endsWith('.music.126.net') ||
      u.path.isEmpty) {
    return null;
  }
  return u.replace(scheme: 'https', queryParameters: {'param': '480y480'}).toString();
}

class MusicAccount {
  MusicAccount(this.id, this.name, this.avatar, this._session, {bool client = false}) : _client = client {
    if (id <= 0 ||
        name.isEmpty ||
        _session.isEmpty ||
        _session.values.join().length > 16384 ||
        !_session.containsKey('MUSIC_U') ||
        _session.entries.any(
          (e) => !MusicHttp.allowed.contains(e.key) || e.value.isEmpty || e.value.contains(RegExp(r'[^!-~]|[;,]')),
        )) {
      throw MusicFault.invalid;
    }
  }
  factory MusicAccount._read(MusicMap m) => MusicAccount(
    m['id'] as int,
    _name(m['name']),
    musicImage(m['avatar']),
    Map<String, String>.from(m['session'] as Map),
    client: m['client'] == true,
  );
  final int id;
  final String name;
  final String? avatar;
  final Map<String, String> _session;
  // Old accounts remain on their original HTTPS host until explicitly renewed.
  final bool _client;
  MusicMap _encode() => {'id': id, 'name': name, 'avatar': avatar, 'session': _session, if (_client) 'client': true};
}

class MusicSong {
  const MusicSong(this.id, this.title, this.artist, this.album, this.cover, this.ms, {this.local});
  factory MusicSong.local(MusicTrack t) => MusicSong(0, t.title, t.artist, t.album, null, 0, local: t);
  final int id, ms;
  final String title, artist, album;
  final String? cover;
  final MusicTrack? local;
  bool get online => local == null;
  int get seconds => ms ~/ 1000;
  String get key => online ? 'n$id' : local!.asset;
}

class MusicShelf {
  const MusicShelf(this.id, this.title, {this.cover, this.subtitle = '', this.size = 0});
  final String id, title, subtitle;
  final String? cover;
  final int size;
  static List<MusicShelf> lists(dynamic rows) => [
    for (final m in _rows(rows))
      if (_number(m['id']) > 0 && _name(m['name']).isNotEmpty)
        MusicShelf(
          'p${m['id']}',
          _name(m['name']),
          cover: musicImage(m['coverImgUrl'] ?? m['picUrl']),
          size: _number(m['trackCount']),
          subtitle: _name(_object(m['creator'])['nickname']),
        ),
  ];
}

class MusicDirectory {
  const MusicDirectory({
    this.saved = const [],
    this.featured = const [],
    this.likes = const [],
    this.recent = const [],
    this.partial = false,
  });
  final List<MusicShelf> saved, featured;
  final List<int> likes, recent;
  final bool partial;
}

class MusicLease {
  const MusicLease(this.uri);
  final Uri uri;
}

typedef MusicWeb = Future<MusicResponse> Function(String operation, int id);

/// Only the isolated sign-in surface owns the official page. No URL, script,
/// account or previously saved session can be supplied via this channel.
Future<MusicResponse> _webLogin(String operation, int id) async {
  const channel = MethodChannel('living/music-web');
  try {
    final value = await channel.invokeMapMethod<String, dynamic>(operation, id).timeout(const Duration(seconds: 10));
    final state = value?['state'];
    if (state == 'cancelled') throw MusicFault.cancelled;
    if (state == 'expired') throw MusicFault.expired;
    if (state == 'challenge') throw MusicFault.challenge;
    if (state == 'refused') throw MusicFault.refused;
    if (state == 'busy') throw MusicFault.busy;
    if (state == 'error') throw MusicFault.website;
    if (state == 'offline') throw MusicFault.offline;
    if (state == 'timeout') throw MusicFault.websiteTimeout;
    if (state == 'connect_timeout') throw MusicFault.connectTimeout;
    if (state == 'page_timeout') throw MusicFault.pageTimeout;
    if (state == 'script_timeout') throw MusicFault.scriptTimeout;
    if (state == 'form_timeout') throw MusicFault.formTimeout;
    if (state == 'connect_error') throw MusicFault.connectError;
    if (state == 'secure_error') throw MusicFault.secureError;
    final fields = value?['session'];
    return (
      data: <String, dynamic>{'state': state, if (value?['scanMs'] case final int ms) 'scanMs': ms},
      cookies: <String, String>{
        if (state == 'approved' && fields is Map)
          for (final k in MusicHttp.allowed)
            if (fields[k] case final String v) k: v,
      },
    );
  } on MusicFault {
    rethrow;
  } on TimeoutException {
    throw MusicFault.websiteTimeout;
  } on Object {
    throw MusicFault.website;
  }
}

class MusicPair {
  MusicPair._(this._web, this.phone)
    : _id = ++_serial,
      _until = DateTime.now().add(Duration(seconds: phone ? 300 : 150));
  final bool phone;
  static int _serial = 0;
  final MusicWeb? _web;
  MusicPad? _pad;
  void enableTouchpad() {
    if (phone && _web != null && !_closed && !_cancelled && _pad == null && Platform.isAndroid) {
      final controller = _pad = MusicPad(_id);
      unawaited(controller.open());
    }
  }

  String? _key;
  String? get qrUrl =>
      _key == null || _cancelled || _closed
          ? null
          : Uri.https(MusicHttp.webHost, '/login', {'codekey': _key}).toString();
  Future<void> _shield(bool on) async {
    if (!Platform.isAndroid) return;
    final ok = await const MethodChannel(
      'living/launch',
    ).invokeMethod<bool>('musicShield', on ? _id : -_id).timeout(const Duration(seconds: 2));
    if (on && ok != true) throw MusicFault.unavailable;
  }

  final int _id;
  // Start fail-closed: a silent bridge never earns extra preparation time.
  // A real loading response can activate the bounded native watchdog once.
  // After the scan starts, a later repaint or poll can only shorten its life.
  DateTime _until;
  DateTime get until => _until;
  bool _preparing = false, _scanning = false;
  void _websiteProgress() {
    if (_preparing || _scanning) return;
    _preparing = true;
    _until = _until.add(const Duration(seconds: 310)); // 460 s total, including cleanup.
  }

  void _limitScan(Object? ms) {
    if (ms is! int || ms < 1 || ms > 150000) throw MusicFault.expired;
    _scanning = true;
    final end = DateTime.now().add(Duration(milliseconds: ms));
    if (end.isBefore(_until)) _until = end;
  }

  final _cookies = <String, String>{};
  bool _cancelled = false, _closed = false, _formReady = false;
  bool get formReady => _formReady;
  bool get confirmed => _cookies.containsKey('MUSIC_U');

  void cancel() {
    _cancelled = true;
    _cookies.clear();
    unawaited(_closeWindow());
  }

  Future<void> _closeWindow() async {
    if (_closed) return;
    _closed = true;
    _pad?.close();
    _pad = null;
    try {
      _key = null;
      if (_web case final browser?) {
        await browser('close', _id);
      } else {
        await _shield(false);
      }
    } on Object {
      // The next open must clear and verify the transient store afresh.
    } finally {
      LoginScope.release(this);
    }
  }

  void _ensureActive() {
    if (_cancelled) throw MusicFault.cancelled;
    if (!DateTime.now().isBefore(until)) {
      cancel();
      throw MusicFault.expired;
    }
  }
}

typedef MusicScan = ({bool scanned, MusicAccount? account});
typedef MusicResponse = ({MusicMap data, Map<String, String> cookies});
typedef MusicSend =
    Future<MusicResponse> Function(String route, Map<String, String> fields, Map<String, String> session);

/// No redirects, cookie jar, external API server or logging of request metadata.
/// Each call receives a snapshot of exactly one authorized account.
final class MusicHttp {
  static const allowed = {'MUSIC_U', '__csrf', 'MUSIC_A_T', 'NMTID', '__remember_me', '__clientId'};
  static const clientHost = 'interface.music.163.com';
  static const webHost = 'music.163.com';

  static Map<String, String> responseCookies(Iterable<String> lines, {required String host}) {
    final result = <String, String>{};
    for (final raw in lines) {
      final split = raw.indexOf('=');
      if (split <= 0 || !allowed.contains(raw.substring(0, split).trim())) continue;
      try {
        final c = Cookie.fromSetCookieValue(raw);
        final domain = c.domain?.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
        if (domain != null && domain != host && domain != webHost) continue;
        final path = c.path;
        if (path != null && path.isNotEmpty && path != '/' && path != '/api' && path != '/api/') continue;
        if (!allowed.contains(c.name)) continue;
        if (c.value.isEmpty || (c.maxAge != null ? c.maxAge! <= 0 : (c.expires?.isBefore(DateTime.now()) ?? false))) {
          result.remove(c.name);
        } else if (c.value.length <= 16384 && !c.value.contains(RegExp(r'[^!-~]|[;,]'))) {
          result[c.name] = c.value;
        }
      } on FormatException {
        // A malformed auxiliary cookie must not discard an independent grant.
        continue;
      }
    }
    return result;
  }

  final _client =
      HttpClient()
        ..connectionTimeout = const Duration(seconds: 5)
        ..idleTimeout = const Duration(seconds: 8)
        ..maxConnectionsPerHost = 4;
  void close() => _client.close(force: true);
  Future<MusicResponse> call(
    String route,
    Map<String, String> fields,
    Map<String, String> session, {
    bool client = false,
  }) async {
    final host = client ? clientHost : webHost;
    HttpClientRequest? pending;
    bool expired = false;
    final span = Trial.start(
      'music',
      route.startsWith('login/qrcode/')
          ? 'login'
          : route.contains('player/')
          ? 'resolve'
          : 'catalog',
    );
    Future<MusicResponse> send() async {
      final request = await _client.postUrl(Uri.https(host, '/api/$route'));
      if (expired) {
        request.abort();
        throw MusicFault.cancelled;
      }
      pending = request;
      request.followRedirects = false;
      request.headers.set('Accept', 'application/json');
      request.headers.set('Referer', 'https://music.163.com/');
      request.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      for (final e in session.entries) {
        if (allowed.contains(e.key)) request.cookies.add(Cookie(e.key, e.value));
      }
      final body = utf8.encode(
        Uri(queryParameters: {...fields, if (session.containsKey('__csrf')) 'csrf_token': session['__csrf']}).query,
      );
      request.contentLength = body.length;
      request.add(body);
      final response = await request.close();
      if (response.statusCode != 200) {
        await response.listen(null).cancel();
        throw NetEaseCatalog.fault(response.statusCode);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final part in response) {
        if (bytes.length + part.length > 4 * 1024 * 1024) throw MusicFault.invalid;
        bytes.add(part);
      }
      final raw = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (raw is! MusicMap) throw MusicFault.invalid;
      return (
        data: raw,
        cookies: responseCookies(response.headers[HttpHeaders.setCookieHeader] ?? const [], host: host),
      );
    }

    try {
      final result = await send().timeout(
        const Duration(seconds: 9),
        onTimeout: () {
          expired = true;
          pending?.abort();
          throw TimeoutException('music');
        },
      );
      span.end();
      return result;
    } on Object catch (e) {
      span.end(status: Trial.failure(e));
      if (e is FormatException) throw MusicFault.invalid;
      if (route == 'nuser/account/get') throw MusicFault.auth(e);
      throw MusicFault.of(e);
    }
  }
}

/// Only positive, per-track playback grants qualify. A paid account or fee flag
/// on its own never implies authorization. Unanswered batches are retryable.
class NetEaseCatalog {
  NetEaseCatalog({MusicSend? request, MusicWeb? browser}) : _request = request, _browser = browser ?? _webLogin;

  /// Only for offline protocol regressions and the anonymous workstation probe.
  /// Production sign-in always has exactly one owner, the isolated official website.
  NetEaseCatalog.directProbe({MusicSend? request}) : _request = request, _browser = null {
    if (Platform.isAndroid) throw UnsupportedError('No direct QR grants on Android');
  }
  final MusicWeb? _browser;
  final MusicSend? _request;
  MusicHttp? _http;
  void close() {
    _http?.close();
    _http = null;
  }

  static MusicFault fault(int code) => switch (code) {
    301 || 401 || -460 => MusicFault.expired,
    429 || -2 || 509 => MusicFault.busy,
    403 || 405 || 406 || 460 => MusicFault.restricted,
    0 || 400 || 404 => MusicFault.invalid,
    _ => MusicFault.offline,
  };
  Future<MusicResponse> _send(String route, MusicMap args, [MusicAccount? a, MusicPair? pair]) async {
    assert(a == null || pair == null);
    final fields = {for (final e in args.entries) e.key: e.value is String ? e.value as String : jsonEncode(e.value)};
    final session = Map<String, String>.unmodifiable(pair?._cookies ?? a?._session ?? const {});
    if (_request case final send?) return send(route, fields, session);
    return (_http ??= MusicHttp()).call(route, fields, session, client: a?._client ?? false);
  }

  Future<MusicMap> _post(MusicAccount? a, String route, [MusicMap args = const {}]) async {
    final data = (await _send(route, args, a)).data;
    final code = _number(data['code']);
    if (code != 200) throw fault(code);
    return data;
  }

  // Only fixed protocol outcomes go into Trial. No arbitrary response fields.
  static MusicFault _loginFault(int code) => switch (code) {
    800 || 301 || 401 => MusicFault.expired,
    -462 || -460 || 8810 => MusicFault.challenge,
    8821 || 403 || 405 || 406 || 460 => MusicFault.refused,
    429 || -2 || 509 => MusicFault.busy,
    _ => MusicFault.unavailable,
  };

  Future<T> _auth<T>(int scene, Future<MusicResponse> Function() request, T Function(MusicResponse, int) decode) async {
    final span = Trial.start('music', 'auth');
    final metrics = <String, num>{'scene': scene};
    try {
      final response = await request();
      final code = _number(response.data['code']);
      const known = {
        200,
        301,
        400,
        401,
        403,
        405,
        406,
        429,
        460,
        500,
        502,
        503,
        509,
        800,
        801,
        802,
        803,
        8810,
        8821,
        -2,
        -460,
        -462,
      };
      if (response.data.containsKey('code')) {
        metrics['code'] = known.contains(code) ? (code < 0 ? 10000 - code : code) : 0;
      }
      final result = decode(response, code);
      if (scene == 6) {
        metrics['scene'] = switch (result) {
          'ready' => 7,
          'approved' => 8,
          'clearing' => 9,
          'connecting' => 10,
          'rendering' => 11,
          'preparing' => 12,
          'original' => 13,
          'document' => 14,
          'assets' => 15,
          'scripts' => 16,
          'login_frame' => 17,
          'phone_loading' => 22,
          'phone_ready' => 23,
          _ => 6,
        };
      }
      span.end(metrics: metrics);
      return result;
    } on Object catch (e) {
      final fault = MusicFault.auth(e);
      metrics['reason'] = switch (fault) {
        MusicFault.offline => 1,
        MusicFault.expired => 2,
        MusicFault.challenge => 3,
        MusicFault.refused || MusicFault.restricted => 4,
        MusicFault.busy => 5,
        MusicFault.pending => 6,
        MusicFault.invalid || MusicFault.noGrant => 7,
        MusicFault.different => 8,
        MusicFault.cancelled => 9,
        MusicFault.website => 11,
        MusicFault.websiteTimeout => 12,
        MusicFault.connectTimeout => 13,
        MusicFault.pageTimeout => 14,
        MusicFault.scriptTimeout => 15,
        MusicFault.formTimeout => 16,
        MusicFault.connectError => 17,
        MusicFault.secureError => 18,
        _ => 0,
      };
      span.end(
        status: switch (fault) {
          MusicFault.cancelled => 'cancel',
          _ when fault.webTimeout => 'timeout',
          _ => Trial.failure(e),
        },
        metrics: metrics,
      );
      throw fault;
    }
  }

  // A challenge belongs to this one TV dialog. Never attach a saved account,
  // send it through the PC, or accept credentials before a successful 803.
  Future<MusicPair> _requestQr(MusicPair pair) async {
    await pair._shield(true);
    pair._ensureActive();
    return _auth(1, () => _send('login/qrcode/unikey', {'type': '3'}), (res, code) {
      pair._ensureActive();
      if (code != 200) throw _loginFault(code);
      final key = res.data['unikey'];
      if (key is! String || !RegExp(r'^[a-zA-Z0-9_-]{16,128}$').hasMatch(key)) throw MusicFault.invalid;
      pair._key = key;
      pair._formReady = true;
      return pair;
    });
  }

  Future<MusicPair> begin({bool phone = false, void Function(MusicPair)? onStarting}) async {
    if (phone && _browser == null) throw MusicFault.unavailable;
    final pair = MusicPair._(_browser, phone);
    if (!LoginScope.acquire(pair)) throw MusicFault.website;
    try {
      onStarting?.call(pair);
      pair._ensureActive();
      final web = pair._web;
      if (web == null) return await _requestQr(pair);
      return await _auth(phone ? 20 : 5, () => web(phone ? 'openPhone' : 'open', pair._id), (res, _) {
        pair._ensureActive();
        if (res.data['state'] != 'open') throw MusicFault.website;
        return pair;
      });
    } on Object {
      // Report a failed open only after its profile has been released so
      // an immediate retry can't collide with the previous cleanup.
      if (!pair._cancelled) await pair._closeWindow();
      pair.cancel();
      rethrow;
    }
  }

  Future<MusicScan> check(MusicPair pair, {void Function()? onConfirmed}) async {
    pair._ensureActive();
    if (!pair.confirmed) {
      final web = pair._web;
      final state = await _auth<String>(
        web == null ? 2 : 6,
        () => web != null ? web('poll', pair._id) : _send('login/qrcode/client/login', {'type': '3', 'key': pair._key}),
        (res, code) {
          pair._ensureActive();
          final state =
              web != null
                  ? res.data['state']
                  : switch (code) {
                    801 => 'ready',
                    802 => 'scanned',
                    803 => 'approved',
                    _ => throw _loginFault(code),
                  };
          if (pair.phone) {
            // The mobile page owns all phone entry. Never start or extend a QR timer here.
            if (res.data.containsKey('scanMs')) throw MusicFault.website;
            if (state == 'phone_ready') pair._formReady = true;
            if (state == 'clearing' || state == 'phone_loading' || state == 'phone_ready') return state as String;
            if (state != 'approved') throw MusicFault.website;
          } else if (web != null) {
            if (state == 'scripts' || state == 'login_frame') pair._websiteProgress();
            if (res.data.containsKey('scanMs')) {
              pair._limitScan(res.data['scanMs']);
            } else if (const {'preparing', 'ready', 'scanned', 'original', 'waiting', 'approved'}.contains(state)) {
              pair._limitScan(150000);
            }
          }
          if (state == 'ready' || state == 'scanned') pair._formReady = true;
          if (state is String &&
              const {
                'clearing',
                'connecting',
                'document',
                'assets',
                'scripts',
                'login_frame',
                'rendering',
                'preparing',
                'original',
                'waiting',
                'ready',
                'scanned',
              }.contains(state)) {
            return state;
          }
          if (state != 'approved') throw MusicFault.website;
          if (res.cookies['MUSIC_U']?.isNotEmpty != true) {
            if (pair.phone) throw MusicFault.website;
            if (web == null) throw MusicFault.noGrant;
            throw MusicFault.pending;
          }
          final session = <String, String>{};
          for (final e in res.cookies.entries) {
            if (!MusicHttp.allowed.contains(e.key)) continue;
            if (e.value.isEmpty || e.value.contains(RegExp(r'[^!-~]|[;,]'))) throw MusicFault.invalid;
            session[e.key] = e.value;
          }
          if (session.values.join().length > 16384) throw MusicFault.invalid;
          pair._cookies.addAll(session);
          return 'approved';
        },
      );
      if (state != 'approved') return (scanned: state == 'scanned', account: null);
      unawaited(pair._closeWindow());
    }
    // Retry only the profile call after a grant. Never issue another QR or
    // reuse the previous account when the service is temporarily unreachable.
    pair._ensureActive();
    onConfirmed?.call();
    pair._ensureActive();
    final account = await _identity(pair: pair);
    pair._ensureActive();
    return (scanned: true, account: account);
  }

  Future<MusicAccount> verify(MusicAccount account) => _identity(account: account);

  Future<MusicAccount> _identity({MusicPair? pair, MusicAccount? account}) =>
      _auth(3, () => _send('nuser/account/get', {}, account, pair), (r, code) {
        pair?._ensureActive();
        if (code != 200) throw _loginFault(code);
        final p = r.data['profile'];
        if (p is! MusicMap) throw pair == null ? MusicFault.expired : MusicFault.pending;
        final id = _number(p['userId']);
        final serverId = _number(_object(r.data['account'])['id']);
        if (id <= 0 || (serverId > 0 && serverId != id) || (account != null && id != account.id)) {
          throw MusicFault.different;
        }
        return MusicAccount(id, _name(p['nickname']), musicImage(p['avatarUrl']), {
          ...(pair?._cookies ?? account!._session),
          ...r.cookies,
        }, client: account?._client ?? false);
      });

  static bool playable(MusicMap p) {
    final trial = p['freeTrialInfo'];
    return _number(p['id']) > 0 &&
        _number(p['st'], -1) >= 0 &&
        _number(p['pl']) > 0 &&
        trial == null &&
        p['trialMode'] != true &&
        p['noCopyrightRcmd'] == null;
  }

  static List<MusicSong> authorized(MusicMap data, List<int> ids) {
    if (data['songs'] is! List || data['privileges'] is! List) throw MusicFault.invalid;
    final rights = {for (final p in _rows(data['privileges'])) _number(p['id']): p};
    final songs = <int, MusicSong>{};
    for (final song in _rows(data['songs'])) {
      final id = _number(song['id']), priv = rights[id];
      if (priv == null || !playable(priv) || _name(song['name']).isEmpty || song['noCopyrightRcmd'] != null) continue;
      final album = song['al'];
      songs[id] = MusicSong(
        id,
        _name(song['name']),
        _rows(song['ar']).map((m) => _name(m['name'])).where((s) => s.isNotEmpty).join(' / '),
        album is MusicMap ? _name(album['name']) : '',
        album is MusicMap ? musicImage(album['picUrl']) : null,
        _number(song['dt']),
      );
    }
    if (_rows(data['songs']).any((row) => !rights.containsKey(_number(row['id'])))) {
      // A partial rights response can show verified entries, never the unknown ones.
      if (songs.isEmpty) throw MusicFault.invalid;
    }
    return [
      for (final id in ids)
        if (songs.containsKey(id)) songs[id]!,
    ];
  }

  Future<List<MusicSong>> details(MusicAccount a, Iterable<int> ids) async {
    final wanted = ids.where((e) => e > 0).toList();
    if (wanted.isEmpty) return [];
    final keys = wanted.toSet();
    if (keys.length > 100) throw MusicFault.invalid;
    final data = await _post(a, 'v3/song/detail', {
      'c': [
        for (final i in keys) {'id': i},
      ],
    });
    return authorized(data, wanted);
  }

  Future<MusicDirectory> directory(MusicAccount a) async {
    bool partial = false;
    Future<MusicMap> optional(String path, MusicMap args) async {
      try {
        return await _post(a, path, args);
      } on Object {
        partial = true;
        return {};
      }
    }

    final parts = await Future.wait([
      _post(a, 'user/playlist', {'uid': a.id, 'limit': 200, 'offset': 0, 'includeVideo': false}),
      optional('song/like/get', {'uid': a.id}),
      optional('playlist/list', {'cat': '全部', 'order': 'hot', 'limit': 18, 'offset': 0}),
      optional('play-record/song/list', {'limit': 30}),
    ]);
    if (parts[0]['playlist'] is! List) throw MusicFault.invalid;
    final saved = MusicShelf.lists(parts[0]['playlist']);
    final likes = parts[1]['ids'];
    return MusicDirectory(
      saved: saved,
      featured: MusicShelf.lists(parts[2]['playlists']),
      likes: likes is List ? likes.whereType<int>().where((i) => i > 0).toList() : [],
      recent: [
        for (final row in _rows(_object(parts[3]['data'])['list']))
          if (_number(row['resourceId'] ?? _object(row['data'])['id']) > 0)
            _number(row['resourceId'] ?? _object(row['data'])['id']),
      ],
      partial: partial,
    );
  }

  Future<List<MusicShelf>> browse(MusicAccount a, String section) async {
    final (route, params) = switch (section) {
      '新专辑' => ('album/new', {'area': 'ALL', 'limit': 14, 'offset': 0, 'total': true}),
      '排行榜' => ('toplist', <String, dynamic>{}),
      '收藏的专辑' => ('album/sublist', {'limit': 40, 'offset': 0, 'total': true}),
      '收藏的歌手' => ('artist/sublist', {'limit': 40, 'offset': 0, 'total': true}),
      _ => ('playlist/list', {'cat': section, 'order': 'hot', 'limit': 14, 'offset': 0}),
    };
    final data = await _post(a, route, params);
    if (section == '排行榜') return MusicShelf.lists(data['list']).take(15).toList();
    if (section == '新专辑' || section.startsWith('收藏')) {
      final singer = section == '收藏的歌手';
      return [
        for (final row in _rows(data['albums'] ?? data['data']))
          if (_number(row['id']) > 0 && _name(row['name']).isNotEmpty)
            MusicShelf(
              '${singer ? 'r' : 'a'}${row['id']}',
              _name(row['name']),
              cover: musicImage(row['picUrl'] ?? row['img1v1Url']),
              subtitle: singer ? '歌手' : _name(_object(row['artist'])['name']),
            ),
      ];
    }
    return MusicShelf.lists(data['playlists']);
  }

  Future<List<int>> ids(MusicAccount a, String key) async {
    List<int> list(dynamic rows) => [
      for (final m in _rows(rows))
        if (_number(m['id']) > 0) _number(m['id']),
    ];
    if (key == 'daily') {
      final r = await _post(a, 'v3/discovery/recommend/songs');
      return list(_object(r['data'])['dailySongs']);
    }
    if (key == 'fm') return list((await _post(a, 'v1/radio/get'))['data']);
    if (RegExp(r'^[ar][0-9]+$').hasMatch(key)) {
      final artist = key.startsWith('r');
      final data = await _post(a, artist ? 'v1/artist/${key.substring(1)}' : 'v1/album/${key.substring(1)}');
      return list(data[artist ? 'hotSongs' : 'songs']);
    }
    if (!RegExp(r'^p[0-9]+$').hasMatch(key)) throw MusicFault.invalid;
    final r = await _post(a, 'v6/playlist/detail', {'id': key.substring(1), 'n': 1, 's': 0});
    final p = r['playlist'];
    if (p is! MusicMap || p['trackIds'] is! List) throw MusicFault.invalid;
    return list(p['trackIds']);
  }

  Future<List<int>> search(MusicAccount a, String query) async {
    final r = await _post(a, 'search/get/web', {'s': query, 'type': 1, 'limit': 60, 'offset': 0});
    return [for (final m in _rows(_object(r['result'])['songs'])) _number(m['id'])];
  }

  Future<List<MusicShelf>> related(MusicAccount a, String query, int type) async {
    final r = await _post(a, 'search/get/web', {'s': query, 'type': type, 'limit': 15, 'offset': 0});
    final result = r['result'];
    if (result is! MusicMap) return [];
    if (type == 1000) return MusicShelf.lists(result['playlists']);
    final artist = type == 100;
    return [
      for (final m in _rows(result[artist ? 'artists' : 'albums']))
        if (_number(m['id']) > 0 && _name(m['name']).isNotEmpty)
          MusicShelf(
            '${artist ? 'r' : 'a'}${m['id']}',
            _name(m['name']),
            cover: musicImage(m['picUrl'] ?? m['img1v1Url']),
            subtitle: artist ? '歌手' : '专辑',
          ),
    ];
  }

  Future<void> like(MusicAccount a, int id, bool value) async {
    await _post(a, 'radio/like', {'trackId': id, 'like': value, 'alg': 'itembased', 'time': 0});
  }

  Future<MusicWords> lyrics(MusicAccount a, int id) async {
    final r = await _post(a, 'song/lyric', {'id': id, 'lv': -1, 'tv': -1, 'yv': -1, 'ytv': -1});
    final timed = _object(r['yrc'])['lyric'];
    if (timed is String && timed.isNotEmpty) {
      final parsed = MusicWords.parse(timed);
      if (parsed.cues.isNotEmpty) return parsed;
    }
    final t = _object(r['lrc'])['lyric'];
    return MusicWords.parse(t is String ? t : '');
  }

  /// Invoked only by the user's active connected-library queue. Never cache a
  /// media address or pass account credentials to the artwork or media host.
  Future<MusicLease> lease(MusicAccount a, MusicSong song) async {
    if (song.id <= 0) throw MusicFault.denied;
    final updated = await details(a, [song.id]);
    if (updated.isEmpty) throw MusicFault.denied;
    final response = await _post(a, 'song/enhance/player/url', {
      'ids': [song.id],
      'br': 320000,
    });
    final row = _rows(response['data']).where((s) => s['id'] == song.id).firstOrNull;
    if (row == null) throw MusicFault.invalid;
    if ([401, 301, 429, 509].contains(row['code'])) throw fault(row['code'] as int);
    if (row['freeTrialInfo'] != null || row['url'] == null && [403, 404, -110].contains(row['code'])) {
      throw MusicFault.denied;
    }
    if (row['code'] != 200 || row['url'] is! String) throw MusicFault.offline;
    final uri = Uri.tryParse(row['url'] as String);
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        !uri.host.endsWith('.music.126.net') ||
        uri.path.isEmpty) {
      throw MusicFault.invalid;
    }
    return MusicLease(uri.replace(scheme: 'https'));
  }
}

/// One device-wide account list. No media URLs, search terms or bulk metadata.
/// Session changes are a single encrypted vault commit, serialized against
/// queue checkpoints. A stale account validation can never overwrite a login.
class MusicAccounts {
  static const _vault = MethodChannel('living/vault');
  static const key = 'music.netease.v37';
  List<MusicAccount> accounts = const [];
  MusicAccount? current;
  int generation = 0;
  bool writable = false;
  Map<String, dynamic> _queues = {};
  Future<void> _tail = Future.value();

  Future<void> restore() async {
    await _tail;
    writable = false;
    final token = ++generation;
    final raw = await _vault.invokeMethod<String>('read', key);
    if (token != generation) return;
    final m = raw == null ? <String, dynamic>{} : jsonDecode(raw) as MusicMap;
    final copy = _rows(m['accounts']).map(MusicAccount._read).toList();
    if (copy.length > 12 ||
        copy.map((a) => a.id).toSet().length != copy.length ||
        raw != null && (m['accounts'] is! List || copy.length != (m['accounts'] as List).length)) {
      throw MusicFault.storage;
    }
    final selected = copy.where((a) => a.id == m['active']).firstOrNull;
    if (m['active'] != null && selected == null) throw MusicFault.storage;
    _queues = Map.of((m['queues'] as MusicMap?) ?? {});
    current = selected;
    accounts = List.unmodifiable(copy);
    writable = true;
  }

  MusicMap? get saved {
    final value = _queues['${current?.id}'];
    if (value is! MusicMap ||
        value['ids'] is! List ||
        value['index'] is! int ||
        value['ms'] is! int ||
        value['repeat'] is! int) {
      return null;
    }
    return value;
  }

  MusicMap _settings(MusicAccount? a) => _queues['${a?.id}'] is MusicMap ? _queues['${a?.id}'] as MusicMap : {};
  bool get showLyrics => _settings(current)['lyrics'] != false;
  List<MusicShelf> get pins => [
    for (final p in _rows(_settings(current)['pins']).take(6))
      if (RegExp(r'^[par][0-9]+$').hasMatch(_name(p['id'])))
        MusicShelf(_name(p['id']), _name(p['title']), cover: musicImage(p['cover']), subtitle: '置顶'),
  ];
  Future<void> settings({bool? lyrics, List<MusicShelf>? pinned}) {
    final a = current;
    if (a == null) return Future.value();
    return _serialize(() async {
      if (!identical(a, current)) return;
      await _save(accounts, a, {
        ..._queues,
        '${a.id}': {
          ..._settings(a),
          if (lyrics != null) 'lyrics': lyrics,
          if (pinned != null)
            'pins': [
              for (final p in pinned.take(6)) {'id': p.id, 'title': p.title, 'cover': p.cover},
            ],
        },
      });
    });
  }

  Future<void> _serialize(Future<void> Function() work) {
    final op = _tail.then((_) => work());
    _tail = op.catchError((Object _) {});
    return op;
  }

  Future<void> _save(List<MusicAccount> items, MusicAccount? active, MusicMap queues) async {
    if (!writable || items.length > 12) throw MusicFault.storage;
    try {
      await _vault.invokeMethod<void>('write', {
        'key': key,
        'value': jsonEncode({
          'accounts': items.map((e) => e._encode()).toList(),
          'active': active?.id,
          'queues': queues,
        }),
      });
    } on Object {
      throw MusicFault.storage;
    }
    accounts = List.unmodifiable(items);
    current = active;
    _queues = queues;
  }

  Future<void> select(MusicAccount target, bool Function() valid) => _serialize(() async {
    if (!valid()) throw MusicFault.cancelled;
    final items = [...accounts];
    final i = items.indexWhere((a) => a.id == target.id);
    if (i < 0) {
      items.add(target);
    } else {
      items[i] = target;
    }
    await _save(items, target, _queues);
    generation++;
  });
  Future<void> remove(MusicAccount target) => _serialize(() async {
    await _save(
      accounts.where((a) => a.id != target.id).toList(),
      current?.id == target.id ? null : current,
      Map.of(_queues)..remove('${target.id}'),
    );
    generation++;
  });
  Future<void> saveQueue(
    List<MusicSong> songs,
    int index,
    int ms,
    bool shuffle,
    int repeat, {
    MusicPages? remaining,
    List<MusicSong>? original,
  }) {
    final account = current;
    if (account == null || !writable || songs.isEmpty || !songs[index].online) return Future.value();
    final from = index < 90 ? 0 : index - 30;
    final ids = songs.skip(from).where((s) => s.online).map((s) => s.id).take(4000).toList();
    if (remaining != null && remaining.more) ids.addAll(remaining.ids.skip(remaining.offset).take(4000 - ids.length));
    final value = {
      'ids': ids,
      if (original != null) 'order': original.where((s) => s.online).take(4000).map((s) => s.id).toList(),
      'index': songs.skip(from).take(index - from).where((s) => s.online).length,
      'ms': ms,
      'repeat': repeat,
      'shuffle': shuffle,
    };
    return _serialize(() async {
      if (!identical(account, current)) return;
      await _save(accounts, account, {
        ..._queues,
        '${account.id}': {..._settings(account), ...value},
      });
    });
  }
}

/// Cursor advances only after the entire batch has been checked. Empty batches
/// of ineligible tracks do not mark the next page as unavailable.
class MusicPages {
  MusicPages(this.ids);
  final List<int> ids;
  int offset = 0;
  bool get more => offset < ids.length;
  Future<List<MusicSong>> next(NetEaseCatalog api, MusicAccount account) async {
    var at = offset;
    for (var pass = 0; pass < 4 && at < ids.length; pass++) {
      final batch = ids.skip(at).take(60).toList();
      final ready = await api.details(account, batch);
      at += batch.length;
      if (ready.isNotEmpty) {
        offset = at;
        return ready;
      }
    }
    offset = at;
    return [];
  }
}
