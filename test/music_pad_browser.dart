// Explicit integration check. Only a synthetic loopback remote is served.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/music_pad.dart';

void main() {
  test('Real browser controls the TV-side loopback gesture receiver', () async {
    final events = <String>[];
    final closed = Completer<void>();
    final session = await MusicPadServer.local(
      confirm: (_) async => true,
      deliver: (op, x, y) async {
        events.add(op);
        return true;
      },
      ended: closed.complete,
      lifetime: const Duration(seconds: 110),
    );
    addTearDown(session.close);
    final p = await Process.start('node', ['tools/music_pad_probe.cjs']);
    final err = utf8.decoder.bind(p.stderr).join();
    final out = utf8.decoder.bind(p.stdout).join();
    p.stdin.writeln(session.address.toString());
    await p.stdin.close();
    final code = await p.exitCode.timeout(const Duration(seconds: 95));
    expect(code, 0, reason: await err);
    expect(await out, contains('passed'));
    await closed.future.timeout(const Duration(seconds: 3));
    expect(events, containsAllInOrder(['tap', 'move', 'drag', 'move', 'release', 'keys']));
    expect(events.where((e) => e == 'tap'), hasLength(1));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
