import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import 'cinema_catalog.dart';
import 'cinema_quality.dart';
import 'episode_inventory.dart';
import 'follow_playback.dart';
import 'library.dart';
import 'media_text.dart';
import 'naming_index.dart';
import 'naming_progress.dart';
import 'quark_index.dart';
import 'trial.dart';
import 'watch_hub.dart' show WatchHub;

part 'agent_commands.dart';
part 'agent_follow.dart';
part 'agent_jobs.dart';

int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;
const _vault = MethodChannel('living/vault');

/// Status only. Never propagate the target, grant or response body.
final class TunnelRejected extends HttpException {
  const TunnelRejected(this.status) : super('tunnel unavailable');
  final int status;
}

/// Only connects to the enrolled device over TLS. System roots and proxies
/// are intentionally absent, including when falling back to Bonjour discovery.
final class AgentTransport {
  AgentTransport(Data pair)
    : grant = pair['grantRef'] as String,
      name = pair['serverName'] as String,
      port = pair['port'] as int,
      host = pair['host'] as String {
    if (!RegExp(r'^g-[0-9a-f]{16}\.local$').hasMatch(name) || !_local(InternetAddress(host))) {
      throw const FormatException();
    }
    final tls =
        SecurityContext()
          ..setTrustedCertificatesBytes(utf8.encode(pair['caPem'] as String))
          ..useCertificateChainBytes(utf8.encode(pair['certPem'] as String))
          ..usePrivateKeyBytes(utf8.encode(pair['keyPem'] as String));
    client =
        HttpClient(context: tls)
          ..findProxy = ((_) => 'DIRECT')
          ..connectionTimeout = const Duration(seconds: 4)
          ..idleTimeout = const Duration(seconds: 4)
          ..connectionFactory = (uri, proxy, p) async {
            if (uri.host != name || uri.port != port || uri.scheme != 'https') throw const FormatException();
            return SecureSocket.startConnect(resolved ?? host, port, context: tls);
          };
  }
  @visibleForTesting
  AgentTransport.forTest(HttpClient transport, {required this.name, required this.port})
    : grant = 'test',
      host = '127.0.0.1' {
    client = transport;
  }

  final String name, grant, host;
  Uri _endpoint(String path) => Uri.parse('https://$name:$port/v1/$path');
  String? resolved;
  final int port;
  late final HttpClient client;
  static bool _local(InternetAddress addr) {
    if (addr.type != InternetAddressType.IPv4) return false;
    final b = addr.rawAddress;
    return b[0] == 10 || b[0] == 192 && b[1] == 168 || b[0] == 172 && b[1] >= 16 && b[1] <= 31 || addr.isLoopback;
  }

  // The raw socket is detached only after mutual TLS, grant checks and
  // verification of the selected outbound by the paired computer.
  Future<Socket> youtubeSocket(String host) async {
    final req = await client.getUrl(_endpoint('video/youtube')).timeout(const Duration(seconds: 5));
    req.followRedirects = false;
    req.headers.set('X-Grant-Ref', grant);
    req.headers.set('X-Video-Host', host);
    req.headers.set('Connection', 'Upgrade');
    req.headers.set('Upgrade', 'ghosten-youtube/1');
    final res = await req.close().timeout(const Duration(seconds: 10));
    if (res.statusCode != 101 || res.headers.value('upgrade') != 'ghosten-youtube/1') {
      await res.listen(null).cancel();
      throw TunnelRejected(res.statusCode);
    }
    return res.detachSocket();
  }

  Future<Uint8List> readVisual(String filename, int maxBytes) async {
    if (!RegExp(r'^(?:index\.json|[0-9a-f]{64}\.(?:json|png|jpg|webp))$').hasMatch(filename) || maxBytes <= 0) {
      throw const FormatException();
    }
    final req = await client.getUrl(_endpoint('visuals/$filename')).timeout(const Duration(seconds: 5));
    req.followRedirects = false;
    req.headers.set('X-Grant-Ref', grant);
    final res = await req.close().timeout(const Duration(seconds: 6));
    final limit = maxBytes.clamp(1, filename.endsWith('.json') ? 262144 : 4000000);
    if (res.statusCode != 200 || res.contentLength <= 0 || res.contentLength > limit) {
      await res.listen(null).cancel();
      throw const FormatException();
    }
    final bytes = BytesBuilder(copy: false);
    await for (final b in res.timeout(const Duration(seconds: 6))) {
      if (bytes.length + b.length > limit) throw const FormatException();
      bytes.add(b);
    }
    if (bytes.length != res.contentLength) throw const FormatException();
    return bytes.takeBytes();
  }

  Future<Data> capabilities() async {
    try {
      return await call('GET', 'capabilities');
    } on Exception catch (e) {
      if (e is! IOException && e is! TimeoutException) rethrow;
      final found = await InternetAddress.lookup(
        name,
        type: InternetAddressType.IPv4,
      ).timeout(const Duration(seconds: 4));
      if (!found.any(_local)) throw const FormatException();
      resolved = name;
      return call('GET', 'capabilities');
    }
  }

  Future<Data> call(String verb, String path, [Data? body, String? id, String? trace]) async {
    final event = switch (path.split('?').first.split('/').first) {
      'capabilities' => 'capabilities',
      'search' => 'search',
      'follow' => 'follow',
      'rescue' => 'rescue',
      'cache' => 'cache',
      'commands' => 'commands',
      'jobs' => 'job',
      _ => 'other',
    };
    final span = Trial.start('agent', event, trace: trace);
    int? http;
    try {
      final uri = _endpoint(path);
      final request = await client.openUrl(verb, uri).timeout(const Duration(seconds: 6));
      request.followRedirects = false;
      request.headers.set('X-Grant-Ref', grant);
      request.headers.set('X-Trial-Trace', span.trace);
      if (id != null) request.headers.set('Idempotency-Key', id);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        final b = utf8.encode(jsonEncode(body));
        if (b.length > 65536) throw const FormatException();
        request.contentLength = b.length;
        request.add(b);
      }
      final response = await request.close().timeout(const Duration(seconds: 6));
      http = response.statusCode;
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 5))) {
        if (bytes.length + chunk.length > 262144) throw const FormatException();
        bytes.addAll(chunk);
      }
      if (response.statusCode < 200 || response.statusCode >= 300) throw HttpException('status ${response.statusCode}');
      final result = bytes.isEmpty ? <String, dynamic>{} : jsonDecode(utf8.decode(bytes)) as Data;
      span.end(metrics: {'http': response.statusCode, 'bytes': bytes.length});
      return result;
    } on Object catch (e) {
      final reason = switch (e) {
        TimeoutException() => 1,
        TlsException() => 2,
        SocketException() => 3,
        HttpException() => 4,
        FormatException() => 5,
        _ => 0,
      };
      span.end(status: Trial.failure(e), metrics: {'reason': reason, if (http != null) 'http': http});
      rethrow;
    }
  }
}

class LivingAgent {
  LivingAgent(this.api, this.lib, this.index, this.active, this.flags, this.state);
  static DateTime fastUntil = DateTime.fromMillisecondsSinceEpoch(0);
  final AgentTransport api;
  final LivingLibrary lib;
  final NamingIndex index;
  final bool Function() active;
  final Data flags, state;
  static Future<bool> run(Data pair, LivingLibrary lib, NamingIndex index, bool Function() active) async {
    final api = AgentTransport(pair);
    var connection = AiConnection.offline;
    try {
      final flags = await api.capabilities();
      if (!active() || flags['grantRef'] != api.grant) return false;
      final key = 'agent.${tag([index.member, api.grant])}';
      final raw = await _vault.invokeMethod<String>('read', key);
      final state = raw == null ? <String, dynamic>{} : jsonDecode(raw) as Data;
      final job = LivingAgent(api, lib, index, active, flags, state);
      if (active() && (flags['management'] == true || flags['importShares'] == true)) {
        try {
          await job.commands();
        } on Object {
          // The next sync reuses the durable command receipt.
        }
      }
      if (active() &&
          flags['follow25'] != null &&
          flags['titles'] == true &&
          flags['management'] == true &&
          flags['metadata'] == true &&
          !lib.kids) {
        try {
          await job.follow();
        } on Object {
          /* Keep ordinary indexing independent of the follow queue. */
        }
      }
      if (active() && flags['identify'] == true) {
        try {
          await job.identify();
        } on Object {
          // A naming outage does not disable the independent artwork feed.
        }
      }
      if (active() && flags['metadata'] == true && flags['visuals'] == true && !lib.kids && await job.paired()) {
        try {
          await lib.syncVisuals(api.readVisual, active: active);
          if (active() && lib.moreVisuals) fastUntil = DateTime.now().add(const Duration(seconds: 8));
        } on Object {
          /* Existing artwork remains available offline. */
        }
      }
      connection = flags['identify'] == true ? AiConnection.ready : AiConnection.disabled;
      return active() && flags['metadata'] == true && await job.paired();
    } on Object {
      // No credential, filename, response or raw exception in logs or UI.
      return false;
    } finally {
      api.client.close(force: true);
      if (active()) lib.reportNames(index, connection);
    }
  }

  Future<void> save() => _vault.invokeMethod<void>('write', {
    'key': 'agent.${tag([index.member, api.grant])}',
    'value': jsonEncode(state),
  });
  Future<bool> paired() async {
    if (!active()) return false;
    final raw = await NamingIndex.storage.invokeMethod<String>('pair');
    return active() && raw != null && (jsonDecode(raw) as Data)['grantRef'] == api.grant;
  }
}
