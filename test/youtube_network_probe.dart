// Explicit local integration probe. The parent creates a disposable pairing and
// supplies a one-time private path only to the test process.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_client.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';

void main() {
  final deviceAuth = Platform.environment['GHOSTEN_PROBE_DEVICE_AUTH'] == '1';
  test(
    deviceAuth ? 'mTLS device authorization without sign-in' : 'mTLS public playback without credentials',
    () async {
      final file = File(Platform.environment['GHOSTEN_TEST_YOUTUBE_PAIR']!);
      final data = jsonDecode(await file.readAsString()) as VideoMap;
      final agent = AgentTransport(data);
      var media = false;
      final link = YouTubeLink(
        '家庭',
        readConfig: () => agent.call('GET', 'video/config'),
        openTunnel: (name) async {
          final s = await agent.youtubeSocket(name);
          if (name.endsWith('.googlevideo.com')) media = true;
          return s;
        },
      );
      final api = YouTubeVideo('家庭', link: link);
      try {
        if (Platform.environment['GHOSTEN_TUNNEL_BURST'] == '1') {
          // Hold the full, bounded TV socket budget. Never request media or sign in.
          final sockets = <Socket>[];
          final errors = <String>[];
          try {
            for (var group = 0; group < 4; group++) {
              await Future.wait(
                List.generate(4, (i) async {
                  try {
                    sockets.add(await agent.youtubeSocket(i.isEven ? 'www.youtube.com' : 'i.ytimg.com'));
                  } on IOException catch (e) {
                    errors.add(e.runtimeType.toString());
                  }
                }),
              );
            }
            stdout.writeln('tunnels ${sockets.length}/16; rejected ${errors.length}');
            expect((await link.config())['configured'], false);
            expect(sockets.length, 16);
          } finally {
            for (final socket in sockets) {
              socket.destroy();
            }
          }
          return;
        }
        if (deviceAuth) {
          final qr = await api.login();
          try {
            expect(qr.code.isNotEmpty && qr.expiry > 0, isTrue);
            stdout.writeln('device_code accepted');
            final interval = qr.interval;
            await Future<void>.delayed(Duration(milliseconds: interval));
            final result = await api.poll(qr);
            expect(result == null && interval == qr.interval, isTrue);
            stdout.writeln('authorization_pending confirmed');
          } finally {
            qr.cancel();
          }
          await expectLater(api.poll(qr), throwsA(VideoError.cancelled));
          return;
        }
        expect((await link.config())['configured'], false);
        final bytes = await api.artwork('https://i.ytimg.com/vi/jNQXAC9IVRw/default.jpg');
        expect(bytes.length, greaterThan(300));
        expect(bytes.take(2), [255, 216]);
        await expectLater(agent.youtubeSocket('localhost'), throwsA(isA<HttpException>()));
        expect(YouTubeLink.accepts('www.youtube.com.attacker.example'), isFalse);
        final port = await link.port();
        final result = await Process.run(
          Platform.environment['GHOSTEN_PROBE_PYTHON']!,
          ['-B', Platform.environment['GHOSTEN_PROBE_SCRIPT']!],
          environment: {'GHOSTEN_LOOPBACK_TEST_PORT': port.toString()},
        );
        // Only numeric states. Keep URLs, headers and browser internals out of the report.
        for (final line in (result.stdout as String).split('\n')) {
          if (line.startsWith('seconds') || line.startsWith('verified')) stdout.writeln(line);
        }
        expect(media, isTrue);
        expect(result.exitCode, 0);
        link.close();
        await expectLater(
          Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 2)),
          throwsA(isA<SocketException>()),
        );
      } finally {
        api.close();
        agent.client.close(force: true);
      }
    },
    timeout: const Timeout(Duration(seconds: 120)),
  );
}
