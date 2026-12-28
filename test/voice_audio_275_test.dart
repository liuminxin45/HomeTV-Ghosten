import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghosten_player/pages_tv/living/voice_audio.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const chan = MethodChannel('living/voice');
  var id = 0;
  List<String> calls = [];
  Future<void> frame(String type, Object data, int key) async {
    await bus.handlePlatformMessage(chan.name, chan.codec.encodeMethodCall(MethodCall(type, [key, data])), null);
    await Future<void>.delayed(Duration.zero);
  }

  setUp(() {
    calls = [];
    bus.setMockMethodCallHandler(chan, (call) async {
      calls.add(call.method);
      if (call.method == 'start') {
        id = (call.arguments as Map<Object?, Object?>)['id']! as int;
        return true;
      }
      return null;
    });
  });
  tearDown(() {
    bus.setMockMethodCallHandler(chan, null);
  });
  test('meter accepts unaligned signed views and quiet/peak values', () {
    final pcm = Uint8List(641);
    expect(VoiceAudio.level(Uint8List.sublistView(pcm, 1)), 0);
    for (int i = 2; i < 641; i += 2) {
      pcm[i] = 128;
    }
    expect(VoiceAudio.level(Uint8List.sublistView(pcm, 1)), 1);
    expect(VoiceAudio.level(Uint8List(0)), 0);
  });
  test('ownership, late data isolation, stop, drain, reentry after native interruption', () async {
    final a = VoiceAudio();
    final seen = <Uint8List>[];
    final errors = <String>[];
    a.frames.listen(
      seen.add,
      onError: (Object e) {
        errors.add((e as PlatformException).code);
      },
    );
    await a.start();
    expect(a.aec, true);
    await expectLater(VoiceAudio().start(), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'busy')));
    await frame('frame', Uint8List(640), id);
    expect(seen.length, 1);
    await a.play(Uint8List(960));
    await a.drain();
    await a.interrupt();
    await a.stop();
    final prevId = id;
    await a.start();
    await frame('frame', Uint8List(640), prevId);
    await frame('frame', Uint8List(1), id);
    await frame('error', 'busy', prevId);
    expect(seen.length, 1);
    expect(errors, isEmpty);
    await frame('error', 'busy', id);
    expect(errors, ['busy']);
    await a.start();
    await a.dispose();
    expect(calls, ['start', 'play', 'drain', 'interrupt', 'stop', 'start', 'start', 'stop']);
  });
  test('permission failure releases owner', () async {
    bus.setMockMethodCallHandler(chan, (call) async {
      throw PlatformException(code: 'permission');
    });
    final audio = VoiceAudio();
    await expectLater(audio.start(), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'permission')));
    await expectLater(audio.start(), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'permission')));
    await audio.dispose();
  });
  test('canceled permission result never claims the next session', () async {
    final grant = Completer<bool>();
    var first = true;
    bus.setMockMethodCallHandler(chan, (call) async {
      if (call.method != 'start') return null;
      if (first) {
        first = false;
        return grant.future;
      }
      return false;
    });
    final a = VoiceAudio();
    final result = expectLater(a.start(), throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'canceled')));
    await a.stop();
    await a.start();
    grant.complete(true);
    await result;
    expect(a.aec, false);
    await a.dispose();
  });
}
