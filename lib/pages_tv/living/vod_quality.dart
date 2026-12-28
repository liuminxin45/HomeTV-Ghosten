import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'vod_library.dart';

/// Timings to the first response bytes and recognizable media respectively.
/// Media3 remains the authority on whether the stream actually decodes.
class VodSample {
  const VodSample(this.firstByteMs, this.mediaMs, {this.prefixKbps});
  final int? prefixKbps;
  final int firstByteMs;
  final int mediaMs;
}

abstract interface class VodProbe {
  Future<VodSample?> sample(Uri uri);
  void cancel();
}

bool _publicUri(Uri uri) =>
    uri.scheme == 'https' &&
    uri.userInfo.isEmpty &&
    uri.port > 0 &&
    uri.port <= 65535 &&
    !uri.hasFragment &&
    uri.host.contains('.') &&
    !uri.host.endsWith('.local') &&
    !uri.host.endsWith('.localhost') &&
    InternetAddress.tryParse(uri.host) == null;

bool _routable(InternetAddress address) {
  final b = address.rawAddress;
  if (b.length == 16) return (b.first & 0xe0) == 0x20;
  return b[0] > 0 &&
      b[0] < 224 &&
      b[0] != 10 &&
      b[0] != 127 &&
      !(b[0] == 169 && b[1] == 254) &&
      !(b[0] == 100 && b[1] >= 64 && b[1] <= 127) &&
      !(b[0] == 172 && b[1] >= 16 && b[1] <= 31) &&
      !(b[0] == 192 && b[1] == 168) &&
      !(b[0] == 198 && (b[1] == 18 || b[1] == 19));
}

/// At most two playlists and one segment prefix. Never request keys, attach
/// cloud credentials or follow redirects. Stop if the server ignores Range.
class VodHttpProbe implements VodProbe {
  static const segmentBytes = 64 * 1024;
  static int? transferRate(int afterFirst, int elapsedMs) =>
      afterFirst >= 8192 && elapsedMs >= 12 ? afterFirst * 8 ~/ elapsedMs : null;
  void Function(int milliseconds)? onPlaylist;
  HttpClient? _client;
  bool _cancelled = false;

  @override
  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
    _client = null;
  }

  Future<ConnectionTask<Socket>> _connect(Uri uri, String? proxyHost, int? proxyPort) async {
    if (_cancelled || proxyHost != null || !_publicUri(uri)) throw const HttpException('Unavailable');
    final addresses = await InternetAddress.lookup(uri.host);
    final address = addresses.where(_routable).firstOrNull;
    if (_cancelled || address == null) throw const HttpException('Unavailable');
    // Pin the resolved address; its original DNS name is retained for TLS.
    final task = await SecureSocket.startConnect(address, uri.port);
    if (_cancelled) task.cancel();
    return task;
  }

  @override
  Future<VodSample?> sample(Uri uri) async {
    if (_cancelled || !_publicUri(uri)) return null;
    final watch = Stopwatch()..start();
    int? first, prefixKbps;
    final client = _client = HttpClient();
    try {
      client
        ..autoUncompress = false
        ..connectionTimeout = Duration(seconds: uri.host == 'upload.wikimedia.org' ? 6 : 2)
        ..connectionFactory = _connect;
      final ok = await inspect(uri, (target, limit) async {
        if (_cancelled) throw const HttpException('Cancelled');
        final request = await client.getUrl(target);
        request.followRedirects = false;
        if (target.host == 'upload.wikimedia.org') {
          request.headers.set(HttpHeaders.userAgentHeader, 'GhostenTV/3.4 (personal TV; film playback)');
        }
        final last = limit - 1;
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-$last');
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close();
        if (response.statusCode != 200 && response.statusCode != 206) return Uint8List(0);
        final bytes = BytesBuilder(copy: false);
        int? startMs;
        var firstLength = 0;
        await for (final part in response) {
          if (part.isEmpty) continue;
          first ??= watch.elapsedMilliseconds;
          if (startMs == null) {
            startMs = watch.elapsedMilliseconds;
            firstLength = part.length;
          }
          bytes.add(part.sublist(0, min(limit - bytes.length, part.length)));
          if (bytes.length >= limit) break;
        }
        final data = bytes.takeBytes();
        final elapsed = watch.elapsedMilliseconds - (startMs ?? watch.elapsedMilliseconds);
        final delta = data.length - firstLength;
        prefixKbps = transferRate(delta, elapsed);
        if (data.length >= 8 && ascii.decode(data.sublist(0, 7), allowInvalid: true) == '#EXTM3U') {
          onPlaylist?.call(first ?? watch.elapsedMilliseconds);
        }
        return data;
      });
      return ok
          ? VodSample(first ?? watch.elapsedMilliseconds, watch.elapsedMilliseconds, prefixKbps: prefixKbps)
          : null;
    } finally {
      cancel();
    }
  }

  static Future<bool> inspect(Uri root, Future<Uint8List> Function(Uri, int) fetch) async {
    var target = root;
    var segment = false;
    var encrypted = false;
    final visited = <Uri>{};
    for (var depth = 0; depth < 3; depth++) {
      if (!_publicUri(target) || !visited.add(target)) return false;
      final data = await fetch(target, segment ? segmentBytes : 16384);
      if (data.length < 8) return false;
      // An EBML magic alone can be generic Matroska data. Require a WebM
      // document type and video track in the bounded playback probe.
      if (data.length >= 512 && data[0] == 0x1a && data[1] == 0x45 && data[2] == 0xdf && data[3] == 0xa3) {
        final header = latin1.decode(data);
        return header.substring(0, 128).contains('webm') && RegExp(r'V_(VP8|VP9|AV1)').hasMatch(header);
      }
      final marker = ascii.decode(data.sublist(4, 8), allowInvalid: true);
      if (const {'ftyp', 'styp', 'moof', 'moov', 'mdat'}.contains(marker)) return true;
      if (data.length > 376 && data[0] == 0x47 && data[188] == 0x47 && data[376] == 0x47) return true;
      if (segment) {
        // Encrypted HLS bytes need not have a clear TS header.
        return encrypted &&
            data.length >= 512 &&
            !utf8.decode(data.take(80).toList(), allowMalformed: true).trimLeft().startsWith('<');
      }
      final lines = const LineSplitter().convert(utf8.decode(data, allowMalformed: true));
      if (lines.isEmpty || lines.first.trim() != '#EXTM3U') return false;
      String? next;
      var expectsMedia = false;
      var expectsVariant = false;
      for (final raw in lines.skip(1)) {
        final line = raw.trim();
        if (line.startsWith('#EXT-X-KEY:')) encrypted = !line.contains('METHOD=NONE');
        if (line.startsWith('#EXTINF:')) expectsMedia = true;
        if (line.startsWith('#EXT-X-STREAM-INF:')) expectsVariant = true;
        if (line.isNotEmpty && !line.startsWith('#') && (expectsMedia || expectsVariant)) {
          next = line;
          break;
        }
      }
      if (next == null || next.length > 4096 || next.contains(r'\')) return false;
      segment = expectsMedia;
      target = target.resolve(next);
    }
    return false;
  }
}

class _Performance {
  DateTime updated = DateTime.now();
  int? startup;
  int? latency;
  bool playlist = false;
  DateTime? failure;

  bool get unstable => failure != null && DateTime.now().difference(failure!) < const Duration(seconds: 75);
  bool get expired => DateTime.now().difference(updated) > const Duration(minutes: 10);
}

/// Metrics stay in memory and never include the episode URL, credentials or
/// query string. A failed server cannot penalize every server on a site.
class VodQuality {
  static final shared = VodQuality();
  final _stats = <(String, String, String), _Performance>{};
  void clear() => _stats.clear();

  _Performance? _get(VodRoute route, {bool write = false}) {
    if (!canProbe(route)) return null;
    final key = (route.sourceId, Uri.parse(route.url).host, route.name);
    final current = _stats[key];
    if (current != null && !current.expired) {
      if (write) current.updated = DateTime.now();
      return current;
    }
    if (!write) return null;
    _stats.remove(key);
    if (_stats.length >= 256) _stats.remove(_stats.keys.first);
    return _stats[key] = _Performance();
  }

  bool canProbe(VodRoute route) {
    if (route.sourceId.isEmpty) return false;
    final uri = Uri.tryParse(route.url);
    return uri != null && _publicUri(uri);
  }

  String? label(VodRoute route) {
    final data = _get(route);
    if (data == null) return null;
    if (data.unstable) return '近期失败';
    final ms = data.latency;
    if (ms != null) return data.playlist ? '清单 $ms ms' : '$ms ms';
    final startup = data.startup;
    return startup == null ? null : '起播 $startup ms';
  }

  void sampled(VodRoute route, VodSample sample) {
    final data = _get(route, write: true);
    if (data == null) return;
    data.latency = sample.mediaMs;
    data.playlist = false;
  }

  void playlist(VodRoute route, int ms) {
    final data = _get(route, write: true);
    if (data == null) return;
    data.latency = ms;
    data.playlist = true;
  }

  void failed(VodRoute route) {
    _get(route, write: true)?.failure = DateTime.now();
  }

  void played(VodRoute route, int? startupMs) {
    final data = _get(route, write: true);
    if (data == null) return;
    data.failure = null;
    if (startupMs != null) {
      data.startup = data.startup == null ? startupMs : (data.startup! + startupMs * 2) ~/ 3;
    }
  }

  int score(VodRoute route, VodSample? current, {bool rejected = false}) {
    final history = _get(route);
    // A good probe outranks a previous episode, but a recent real playback
    // failure (decoder, server ban, etc.) outweighs a quick HTTP response.
    final penalty = (history?.unstable ?? false) ? 4000 : 0;
    final startup = ((history?.startup ?? 2200).clamp(0, 10000) - 2200) ~/ 5;
    if (current == null) return (rejected ? 10000 : 3000) + (history?.latency ?? 800) + penalty + startup;
    return current.mediaMs + current.firstByteMs ~/ 4 + penalty + startup;
  }
}

/// An independent, bounded race for one episode. Never remove an untested or
/// inconclusive route; many CDNs serve Media3 while rejecting Range probes.
class VodRace {
  VodRace({
    VodQuality? quality,
    this.createProbe = VodHttpProbe.new,
    this.onSample,
    this.onInconclusive,
    this.valid,
    this.parallelism = 3,
    this.limit = 6,
    this.budget = const Duration(milliseconds: 1550),
    this.grace = const Duration(milliseconds: 180),
  }) : quality = quality ?? VodQuality.shared;

  final VodQuality quality;
  final VodProbe Function() createProbe;
  final void Function(int index, VodSample sample)? onSample;
  final void Function(int index)? onInconclusive;
  final bool Function()? valid;
  final int parallelism, limit;
  final Duration budget;
  final Duration grace;
  final _active = <VodProbe>{};
  final _done = Completer<void>();
  Timer? _deadline;
  Timer? _settle;

  void cancel() {
    if (_done.isCompleted) return;
    _done.complete();
    _deadline?.cancel();
    _settle?.cancel();
    // Closing a socket can synchronously run a worker's finally clause.
    final pending = _active.toList();
    _active.clear();
    for (final probe in pending) {
      probe.cancel();
    }
  }

  Future<List<int>> order(List<VodRoute> routes, List<int> input) async {
    final samples = <int, VodSample>{};
    final playlists = <int, int>{};
    final rejected = <int>{};
    final indices = input.toList();
    final original = {for (final (i, index) in input.indexed) index: i};
    void rank() {
      final scores = {
        for (final i in input)
          i:
              quality.score(routes[i], samples[i], rejected: rejected.contains(i)) -
              (playlists.containsKey(i) && !samples.containsKey(i) && !rejected.contains(i) ? 850 : 0),
      };
      indices.sort((a, b) {
        final score = scores[a]!.compareTo(scores[b]!);
        return score != 0 ? score : original[a]!.compareTo(original[b]!);
      });
    }

    rank();
    bool live() {
      if (_done.isCompleted) return false;
      if (valid?.call() ?? true) return true;
      cancel();
      return false;
    }

    final pool = indices.where((i) => quality.canProbe(routes[i])).take(limit.clamp(1, 6)).toList();
    if (!live() || pool.isEmpty) return indices;
    _deadline = Timer(budget, cancel);
    var cursor = 0;
    final lanes = min(parallelism.clamp(1, 3), pool.length);
    var workers = lanes;
    Future<void> worker() async {
      try {
        while (live() && cursor < pool.length) {
          final i = pool[cursor++];
          final route = routes[i];
          final probe = createProbe();
          if (probe is VodHttpProbe) {
            probe.onPlaylist = (ms) {
              if (!live()) return;
              playlists[i] = ms;
              quality.playlist(route, ms);
            };
          }
          _active.add(probe);
          try {
            final result = await probe.sample(Uri.parse(route.url));
            if (!live()) return;
            if (result == null) {
              rejected.add(i);
            } else {
              samples[i] = result;
              onSample?.call(i, result);
              quality.sampled(route, result);
              _settle ??= Timer(grace, cancel);
            }
          } on Object {
            if (live()) rejected.add(i);
          } finally {
            if (_active.remove(probe)) probe.cancel();
          }
        }
      } finally {
        if (--workers == 0) cancel();
      }
    }

    for (var i = 0; i < lanes; i++) {
      unawaited(worker());
    }
    await _done.future;
    if (valid?.call() ?? true) {
      if (onInconclusive case final notify?) rejected.forEach(notify);
    }
    rank();
    return indices;
  }
}
