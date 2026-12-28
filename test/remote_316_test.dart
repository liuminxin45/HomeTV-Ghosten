import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/agent_client.dart';
import 'package:ghosten_player/pages_tv/living/hold.dart';
import 'package:ghosten_player/pages_tv/living/video_source.dart';

void main() {
  testWidgets('a pending physical press belongs only to its original focused control', (t) async {
    final a = FocusNode(), b = FocusNode();
    final hold = RemoteHold();
    var taps = 0, menus = 0, slot = 1;
    KeyEventResult key(FocusNode node, KeyEvent e) =>
        hold.handle(e, target: slot, onTap: () => taps++, onHold: () => menus++)
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
    await t.pumpWidget(
      Column(
        children: [
          Focus(focusNode: a, onKeyEvent: key, child: const SizedBox()),
          Focus(focusNode: b, onKeyEvent: key, child: const SizedBox()),
        ],
      ),
    );
    a.requestFocus();
    await t.pump();
    const ok = LogicalKeyboardKey.select;
    await t.sendKeyDownEvent(ok);
    b.requestFocus();
    await t.pump();
    await t.pump(const Duration(milliseconds: 650));
    await t.sendKeyUpEvent(ok);
    expect((taps, menus), (0, 0));
    await t.sendKeyDownEvent(ok);
    slot++;
    await t.sendKeyUpEvent(ok);
    expect((taps, menus), (0, 0));
    await t.sendKeyDownEvent(ok);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump(const Duration(milliseconds: 650));
    await t.sendKeyUpEvent(ok);
    expect((taps, menus), (0, 0));
    await t.sendKeyEvent(ok);
    await t.sendKeyDownEvent(ok);
    await t.pump(const Duration(milliseconds: 650));
    await t.sendKeyUpEvent(ok);
    expect((taps, menus), (1, 1));
    await t.sendKeyDownEvent(ok);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump(const Duration(milliseconds: 650));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.sendKeyUpEvent(ok);
    expect((taps, menus), (1, 1));
    hold.cancel();
    await t.pumpWidget(const SizedBox());
    a.dispose();
    b.dispose();
  });

  test('artwork saturation leaves room for the catalog and authorization', () async {
    final ip = InternetAddress.loopbackIPv4;
    final sink = await ServerSocket.bind(ip, 0);
    final sockets = <Socket>[];
    final listener = sink.listen(sockets.add);
    final admissions = <String, int>{};
    final link = YouTubeLink(
      'test',
      openTunnel: (host) async {
        final calls = admissions.update(host, (n) => n + 1, ifAbsent: () => 1);
        if (host == 'www.youtube.com' && calls == 1) throw const TunnelRejected(503);
        if (host == 'youtubei.googleapis.com') throw const TunnelRejected(403);
        return Socket.connect(ip, sink.port);
      },
    );
    final port = await link.port();
    Future<int> connect(String host) async {
      final s = await Socket.connect(ip, port);
      sockets.add(s);
      final response = Completer<int>();
      s.listen(
        (v) {
          if (!response.isCompleted) response.complete(int.parse(String.fromCharCodes(v).split(' ')[1]));
        },
        onError: (Object _) {
          if (!response.isCompleted) response.complete(-1);
        },
      );
      s.write('CONNECT $host:443 HTTP/1.1\r\nHost: $host:443\r\n\r\n');
      await s.flush();
      return response.future.timeout(const Duration(seconds: 5));
    }

    try {
      const cover = 'i.ytimg.com';
      expect(await connect('www.youtube.com'), 200);
      expect(admissions['www.youtube.com'], 2);
      expect(await connect('youtubei.googleapis.com'), 503);
      expect(admissions['youtubei.googleapis.com'], 1);
      for (var n = 1; n < 14; n++) {
        expect(await connect(cover), 200);
      }
      final extra = connect(cover);
      expect(await connect('youtube.googleapis.com'), 200);
      expect(await connect('oauth2.googleapis.com'), 200);
      expect(link.active, 16);
      expect(await extra, 503);
      expect(link.active, 16);
      sockets.first.destroy();
      expect(await connect('youtube.googleapis.com'), 200);
      expect(link.active, 16);
    } finally {
      link.close();
      await listener.cancel();
      for (final socket in sockets) {
        socket.destroy();
      }
      await sink.close();
    }
  });
}
