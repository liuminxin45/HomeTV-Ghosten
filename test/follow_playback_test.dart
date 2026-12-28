import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/follow_playback.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('living/follow-proof');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('playback requires a positive native verdict and binds only the exact private route', () async {
    expect(FollowPlayback.forRoute('https://example.com/movie.mp4'), isNull);
    const route = 'private:q.slot.fixture';
    final key = FollowPlayback.digest(route);
    final proof = FollowPlayback.forRoute(route)!;
    final calls = <MethodCall>[];
    var advanced = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'arm' || (call.method == 'check' && advanced);
    });
    await proof.arm();
    await proof.check();
    expect(FollowPlayback.confirmed(key), isFalse);
    advanced = true;
    await proof.check();
    expect(FollowPlayback.confirmed(key), isTrue);
    expect(FollowPlayback.confirmed(FollowPlayback.digest('private:q.other.fixture')), isFalse);
    proof.close();
    expect(calls.map((c) => c.method), ['arm', 'check', 'check', 'stop']);
    expect(calls.map((c) => c.arguments), everyElement(isA<int>()));
  });

  test('a public session needs native advancement, reports exactly once and never records private history', () async {
    var advanced = false;
    var count = 0;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'arm' || (call.method == 'check' && advanced),
    );
    final proof = FollowPlayback.forSession(null);
    await proof.arm();
    await proof.check(onVerified: () => count++);
    expect(count, 0);
    advanced = true;
    await proof.check(onVerified: () => count++);
    await proof.check(onVerified: () => count++);
    expect(count, 1);
    proof.close();
  });

  test('unavailable proof channel cannot imply playback or break a session', () async {
    const route = 'private:q.slot.unavailable';
    final proof = FollowPlayback.forRoute(route)!;
    await proof.arm();
    await proof.check();
    proof.close();
    expect(FollowPlayback.confirmed(FollowPlayback.digest(route)), isFalse);
  });

  test('first frame is single-use, session scoped, and alone cannot confirm viewing', () async {
    final tokens = <int>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'arm') tokens.add(call.arguments as int);
      return true;
    });
    Future<void> frame(int token, int ms) => messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('rendered', [token, ms])),
      null,
    );
    final old = FollowPlayback.forSession(null);
    await old.arm();
    const route = 'private:q.slot.isolated';
    final current = FollowPlayback.forSession(route);
    await current.arm();
    old.close();
    await frame(tokens.first, 5);
    expect(current.firstFrame, isNull);
    await frame(tokens.last, 187);
    await frame(tokens.last, 850);
    expect(current.firstFrame, const Duration(milliseconds: 187));
    expect(FollowPlayback.confirmed(FollowPlayback.digest(route)), isFalse);
    current.close();
  });
}
