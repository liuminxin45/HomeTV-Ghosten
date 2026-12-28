part of 'video_source.dart';

/// A short-lived loopback listener, never bound to LAN. A request is never
/// retried via a normal HttpClient, including artwork and OAuth refresh.
class YouTubeLink {
  YouTubeLink(this.member, {this.openTunnel, this.readConfig});
  final String member;
  final Future<Socket> Function(String)? openTunnel;
  final Future<VideoMap> Function()? readConfig;
  AgentTransport? _agent;
  Future<AgentTransport>? _opening;
  Future<int>? _binding;
  ServerSocket? _listener;
  final _sockets = <Socket>{};
  bool _closed = false;
  int active = 0;
  int _waiting = 0;
  // Only API hosts, no account, path or URL retained. A failed OAuth socket
  // must never be used to explain an unrelated catalog read.
  final _failures = <String, (int, VideoError)>{};
  // Reserve room for catalog/authorization when artwork and the embedded
  // player compete for sockets. The actual tunnel count remains capped at 16.
  Future<bool> _acquire(String host) async {
    final priority = const {'youtube.googleapis.com', 'oauth2.googleapis.com', 'www.googleapis.com'}.contains(host);
    final limit = priority ? 16 : 14;
    final clock = Stopwatch()..start();
    while (!_closed && active >= limit && clock.elapsedMilliseconds < 1200) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
    if (_closed || active >= limit) return false;
    active++;
    return true;
  }

  static bool accepts(String host) =>
      host.length <= 240 &&
      host.split('.').every((s) => RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(s)) &&
      (const {
            'youtube.com',
            'www.youtube.com',
            'www.youtube-nocookie.com',
            'youtube.googleapis.com',
            'youtubei.googleapis.com',
            'jnn-pa.googleapis.com',
            'oauth2.googleapis.com',
            'accounts.google.com',
            'www.googleapis.com',
            'www.gstatic.com',
            'www.google.com',
            'fonts.gstatic.com',
            'fonts.googleapis.com',
            's.youtube.com',
            'static.doubleclick.net',
            'googleads.g.doubleclick.net',
            'pagead2.googlesyndication.com',
            'tpc.googlesyndication.com',
          }.contains(host) ||
          const ['.googlevideo.com', '.ytimg.com', '.ggpht.com', '.googleusercontent.com'].any(host.endsWith));

  Future<AgentTransport> _connect() async {
    if (_closed) throw VideoError.cancelled;
    final raw = await NamingIndex.storage.invokeMethod<String>('pair');
    if (raw == null) throw VideoError.computer;
    final pair = jsonDecode(raw) as VideoMap;
    if (pair['owner'] != member) throw VideoError.computer;
    final api = AgentTransport(pair);
    try {
      final caps = await api.capabilities();
      if (_closed || caps['grantRef'] != api.grant) throw VideoError.cancelled;
      _agent = api;
      return api;
    } catch (_) {
      api.client.close(force: true);
      throw VideoError.computer;
    }
  }

  Future<AgentTransport> _ready() async {
    if (_closed) throw VideoError.cancelled;
    if (_agent != null) return _agent!;
    final task = _opening ??= _connect();
    try {
      return await task;
    } finally {
      if (identical(task, _opening)) _opening = null;
    }
  }

  Future<VideoMap> config() async {
    if (readConfig != null) return readConfig!();
    final api = await _ready();
    try {
      return await api.call('GET', 'video/config');
    } catch (_) {
      _drop(api);
      throw VideoError.computer;
    }
  }

  void _drop(AgentTransport api) {
    if (identical(api, _agent)) _agent = null;
    api.client.close(force: true);
  }

  Future<int> port() {
    if (_closed) throw VideoError.cancelled;
    return _binding ??= _bind().onError((Object error, StackTrace stack) {
      _binding = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  Future<int> _bind() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      await socket.close();
      throw VideoError.cancelled;
    }
    _listener = socket;
    socket.listen(
      (local) {
        if (_closed || _waiting >= 16) {
          local.destroy();
          return;
        }
        unawaited(_serve(local));
      },
      onError: (Object _) {
        close();
      },
    );
    return socket.port;
  }

  // No data has been forwarded on this socket. The player can recover from
  // one transient admission failure, never from a denial or changed grant.
  Future<Socket> _upstream(String host, {required bool player}) async {
    for (var attempt = 0; ; attempt++) {
      if (_closed) throw VideoError.cancelled;
      final agent = openTunnel == null ? await _ready() : null;
      try {
        return await (openTunnel?.call(host) ?? agent!.youtubeSocket(host));
      } on TunnelRejected catch (e) {
        if (e.status == 401 || e.status == 403) throw VideoError.pairDenied;
        if (e.status == 429) throw VideoError.busy;
        if (e.status != 503) throw VideoError.offline;
        if (!player || attempt != 0) throw VideoError.proxy;
        await Future<void>.delayed(const Duration(milliseconds: 280));
      } on SocketException {
        if (agent != null) {
          if (identical(_agent, agent)) _agent = null;
          agent.client.close();
        }
        throw VideoError.computer;
      }
    }
  }

  Future<void> _serve(Socket local) async {
    _sockets.add(local);
    _waiting++;
    bool reserved = false;
    String? priorityHost;
    int category = 0;
    final trace = Trial.start('video', 'tunnel');
    var opened = false;
    Socket? remote;
    try {
      final headers = Completer<String>();
      final buf = BytesBuilder(copy: false);
      late StreamSubscription<Uint8List> sub;
      sub = local.listen(
        (chunk) {
          if (headers.isCompleted) return;
          buf.add(chunk);
          if (buf.length > 8192) {
            headers.completeError(VideoError.invalid);
            return;
          }
          final row = latin1.decode(buf.toBytes());
          if (row.contains('\r\n\r\n')) {
            sub.pause();
            if (!row.endsWith('\r\n\r\n')) {
              headers.completeError(VideoError.invalid);
              return;
            }
            headers.complete(row.split('\r\n').first);
          }
        },
        onDone: () {
          if (!headers.isCompleted) headers.completeError(VideoError.cancelled);
        },
        onError: (Object _) {
          if (!headers.isCompleted) headers.completeError(VideoError.cancelled);
        },
      );
      final first = await headers.future.timeout(const Duration(seconds: 5));
      final host = RegExp(r'^CONNECT ([a-z0-9.-]+):443 HTTP/1\.[01]$').firstMatch(first)?[1];
      if (host == null || !accepts(host) || _closed) throw VideoError.invalid;
      final priority =
          host == 'youtube.googleapis.com' || host == 'oauth2.googleapis.com' || host == 'www.googleapis.com';
      if (priority) priorityHost = host;
      category =
          priority
              ? 1
              : host.endsWith('.googlevideo.com')
              ? 2
              : host.endsWith('.ytimg.com')
              ? 3
              : 4;
      reserved = await _acquire(host);
      if (!reserved) throw _closed ? VideoError.cancelled : VideoError.busy;
      _waiting--;
      remote = await _upstream(
        host,
        player: category == 2 || host == 'www.youtube.com' || host == 'youtubei.googleapis.com',
      );
      if (_closed) throw VideoError.cancelled;
      final upstream = remote;
      _sockets.add(upstream);
      local.write('HTTP/1.1 200 Connection Established\r\n\r\n');
      await local.flush();
      opened = true;
      trace.end(metrics: {'scene': category, 'count': active});
      final done = Completer<void>();
      void stop([Object? e]) {
        if (!done.isCompleted) done.complete();
      }

      // Pause each direction while its peer is congested. A slow TV must not
      // buffer an entire media response on the Dart heap.
      void relay(StreamSubscription<Uint8List> from, Socket peer, Uint8List data) {
        if (done.isCompleted) return;
        try {
          peer.add(data);
          from.pause(peer.flush().timeout(const Duration(seconds: 15)).then<void>((_) {}, onError: stop));
        } catch (_) {
          stop();
        }
      }

      late StreamSubscription<Uint8List> incoming;
      incoming = upstream.listen(
        (chunk) => relay(incoming, local, chunk),
        onError: stop,
        onDone: stop,
        cancelOnError: true,
      );
      sub.onData((chunk) => relay(sub, upstream, chunk));
      sub.onError(stop);
      sub.onDone(stop);
      sub.resume();
      await done.future;
      await incoming.cancel();
      await sub.cancel();
    } catch (e) {
      if (!opened) {
        final reason = e is TimeoutException ? VideoError.slow : VideoError.of(e);
        if (priorityHost != null && !_closed && reason != VideoError.cancelled) {
          _failures[priorityHost] = ((_failures[priorityHost]?.$1 ?? 0) + 1, reason);
        }
        trace.end(
          status: _closed || e == VideoError.cancelled ? 'cancel' : 'error',
          metrics: {'scene': category, 'reason': reason.logReason, 'count': active},
        );
        try {
          local.write('HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
          await local.flush();
        } catch (_) {}
      }
    } finally {
      _sockets.remove(local);
      _sockets.remove(remote);
      local.destroy();
      remote?.destroy();
      if (reserved) {
        active--;
      } else {
        _waiting--;
      }
    }
  }

  void close() {
    _closed = true;
    _agent?.client.close(force: true);
    unawaited(_listener?.close());
    for (final s in _sockets.toList()) {
      s.destroy();
    }
    _sockets.clear();
  }
}

typedef YouTubeRequest = Future<VideoMap> Function(Uri uri, Map<String, String> headers, Map<String, String>? post);

class _YouTubeHttp {
  _YouTubeHttp(this.link);
  final YouTubeLink link;
  HttpClient? _pictures;
  HttpClient? _client;
  bool closed = false;
  Future<Uint8List> fetch(Uri uri, Map<String, String> headers, Map<String, String>? body, {bool image = false}) async {
    if (closed ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        !YouTubeLink.accepts(uri.host)) {
      throw VideoError.invalid;
    }
    final port = await link.port();
    if (closed) throw VideoError.cancelled;
    HttpClient create() =>
        (HttpClient()
          ..connectionTimeout = const Duration(seconds: 16)
          ..idleTimeout = const Duration(seconds: 3)
          ..maxConnectionsPerHost = 2
          ..findProxy = ((_) => 'PROXY 127.0.0.1:$port')
          ..connectionFactory = ((target, proxy, proxyPort) async {
            if (closed || proxy != '127.0.0.1' || proxyPort != port) throw VideoError.proxy;
            return Socket.startConnect(InternetAddress.loopbackIPv4, port);
          }));
    final c = image ? (_pictures ??= create()) : (_client ??= create());
    final req = await c.openUrl(body == null ? 'GET' : 'POST', uri).timeout(const Duration(seconds: 12));
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    if (body != null) {
      req.headers.contentType = ContentType('application', 'x-www-form-urlencoded', charset: 'utf-8');
      req.add(utf8.encode(Uri(queryParameters: body).query));
    }
    final result = await req.close().timeout(const Duration(seconds: 12));
    final bytes = BytesBuilder();
    await for (final b in result.timeout(const Duration(seconds: 8))) {
      if (bytes.length + b.length > (image ? 2300000 : 1500000)) throw VideoError.invalid;
      bytes.add(b);
    }
    if (closed) throw VideoError.cancelled;
    if (image && (result.statusCode != 200 || result.headers.contentType?.primaryType != 'image')) {
      throw VideoError.invalid;
    }
    if (result.statusCode == 429) throw VideoError.busy;
    if (result.statusCode >= 500) throw VideoError.offline;
    if (result.isRedirect) throw VideoError.invalid;
    if (!image && result.headers.contentType?.subType != 'json') {
      if (result.statusCode == 401) throw VideoError.signedOut;
      if (result.statusCode == 403) throw VideoError.denied;
      if (result.statusCode == 404) throw VideoError.removed;
      throw VideoError.invalid;
    }
    return bytes.takeBytes();
  }

  Future<VideoMap> request(Uri uri, Map<String, String> h, Map<String, String>? body) async {
    final before = link._failures[uri.host];
    try {
      final data = jsonDecode(utf8.decode(await fetch(uri, h, body)));
      if (data is! VideoMap) throw VideoError.invalid;
      return data;
    } on VideoError {
      rethrow;
    } on TimeoutException {
      throw closed ? VideoError.cancelled : VideoError.slow;
    } on FormatException {
      throw VideoError.invalid;
    } on IOException {
      if (closed) throw VideoError.cancelled;
      final failure = link._failures[uri.host];
      if (failure != null && failure != before) throw failure.$2;
      throw VideoError.offline;
    }
  }

  void close() {
    closed = true;
    _client?.close(force: true);
    _pictures?.close(force: true);
    link.close();
  }
}
